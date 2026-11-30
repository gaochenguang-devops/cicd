// Package agent 是 ha-agent 的核心：状态机、围栏、提升、复制链路维护。
package agent

import (
	"context"
	"database/sql"
	"log/slog"
	"sync/atomic"
	"time"

	"mysql-ha-agent/internal/config"
	"mysql-ha-agent/internal/events"
	"mysql-ha-agent/internal/failover"
	"mysql-ha-agent/internal/metrics"
	"mysql-ha-agent/internal/model"
)

// Agent 持有进程内全部运行态。
//
// 并发约定：
//   - Tick 由单个 goroutine 每秒调用，普通字段（epoch/writeOKAt/semisyncOn/
//     各类计时器）只有 Tick 读写，因此不需要锁；
//   - leaderSelf / frozen / noCampaignUntil / resignReason 会被选举 goroutine
//     和 HTTP goroutine 访问，用 atomic；
//   - snap 是 atomic.Pointer，发布后不再修改（copy-on-write）。
type Agent struct {
	Cfg    config.Config
	Log    *slog.Logger
	Self   *sql.DB
	Peer   *sql.DB
	Gate   *failover.Gate
	Events *events.Recorder
	Met    *metrics.Metrics

	// 跨 goroutine 状态
	snap            atomic.Pointer[model.Snapshot]
	leaderSelf      atomic.Bool
	frozen          atomic.Bool
	noCampaignUntil atomic.Int64
	resignReason    atomic.Value // string
	resignCh        chan struct{}

	// Tick 独占状态
	leaderVal     string
	leaderFn      func(context.Context) string
	epoch         int64
	writeOKAt     time.Time
	writeFailCount   int
	semisyncOn    bool
	peerDownSince time.Time
	selfDownSince time.Time
	selfDownCount int
	promoteStuckSince time.Time
	promoteFailCount  int
	nextPromoteAt     time.Time
	lastReplTry   time.Time
	lastState     string
	lastDiverge   string
	fencer        Fencer
}

// New 组装 Agent。leaderFn 用于每轮刷新当前 leader（由 Campaigner 提供）。
func New(cfg config.Config, log *slog.Logger, self, peer *sql.DB,
	gate *failover.Gate, rec *events.Recorder, met *metrics.Metrics,
	leaderFn func(context.Context) string) *Agent {

	a := &Agent{
		Cfg: cfg, Log: log, Self: self, Peer: peer,
		Gate: gate, Events: rec, Met: met,
		resignCh: make(chan struct{}, 1),
		leaderFn: leaderFn,
	}
	a.resignReason.Store("unknown")
	a.initFencer()
	return a
}

// Fencer 返回当前围栏实现。
func (a *Agent) Fencer() Fencer { return a.fencer }

// Snapshot 返回最近一次快照（只读）。
func (a *Agent) Snapshot() *model.Snapshot { return a.snap.Load() }

// Frozen 返回当前围栏冲突标记。
func (a *Agent) Frozen() bool { return a.frozen.Load() }

// ResignReason 返回最近一次让位原因，供选举循环记录日志。
func (a *Agent) ResignReason() string {
	if v, ok := a.resignReason.Load().(string); ok {
		return v
	}
	return "unknown"
}

// ResignCh 是让位信号通道，交给 Campaigner。
func (a *Agent) ResignCh() <-chan struct{} { return a.resignCh }

// NoCampaignUntil 暴露冷静期指针，供选举循环在让位后暂不竞选。
func (a *Agent) NoCampaignUntil() *atomic.Int64 { return &a.noCampaignUntil }

// SetLeader 由选举循环回调，维护"我是否持有领导权"。
func (a *Agent) SetLeader(v bool) { a.leaderSelf.Store(v) }

// Resign 主动让位：立刻放弃 leadership 标记、进入冷静期、通知选举循环。
// 幂等：非 leader 调用无效果。
func (a *Agent) Resign(reason string) {
	if !a.leaderSelf.Load() {
		return
	}
	a.leaderSelf.Store(false)
	a.resignReason.Store(reason)
	a.noCampaignUntil.Store(time.Now().Add(a.Cfg.SelfDownGrace).UnixNano())
	a.Met.ResignTotal.Add(1)
	a.Log.Warn("主动让位", "reason", reason)
	select {
	case a.resignCh <- struct{}{}:
	default:
	}
}

// Unfreeze 校验 token 后解除 FROZEN。返回是否成功。
func (a *Agent) Unfreeze(token string) bool {
	if a.Cfg.AdminToken == "" || token != a.Cfg.AdminToken {
		return false
	}
	a.frozen.Store(false)
	a.Log.Warn("人工解除 FROZEN")
	return true
}

// HandleLeaseLost 在 etcd 租约丢失时执行：强制只读 + 归档事件。
// 调用方随后应退出进程（等价 systemd Restart=always）。
func (a *Agent) HandleLeaseLost(ctx context.Context) {
	a.Met.LeaseLostTotal.Add(1)
	a.leaderSelf.Store(false)
	_ = setReadOnly(ctx, a)
	if a.Events != nil {
		a.Events.Emit(ctx, "lease_lost", map[string]any{"node": a.Cfg.Node})
	}
	a.Log.Error("etcd 租约丢失，已强制只读并退出")
}

// Run 启动 1s tick 循环，ctx 取消后退出。
func (a *Agent) Run(ctx context.Context) {
	tk := time.NewTicker(time.Second)
	defer tk.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tk.C:
			a.safeTick(ctx)
		}
	}
}

func (a *Agent) safeTick(ctx context.Context) {
	defer func() {
		if r := recover(); r != nil {
			a.Met.TickPanicTotal.Add(1)
			a.Log.Error("tick panic", "panic", r)
			// 状态机自身崩了，保守起见进入 FROZEN 并让位
			a.frozen.Store(true)
			a.Resign("tick_panic")
		}
	}()
	a.Tick(ctx)
}
