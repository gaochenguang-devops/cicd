package agent

import (
	"context"
	"database/sql"
	"io"
	"log/slog"
	"testing"
	"time"

	"mysql-ha-agent/internal/config"
	"mysql-ha-agent/internal/metrics"
	"mysql-ha-agent/internal/mysqldb"
)

type stubFencer struct{ err error }

func (s stubFencer) Name() string                    { return "stub" }
func (s stubFencer) Fence(context.Context) error      { return s.err }

func newTestAgent() *Agent {
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	return &Agent{
		Cfg:      config.Config{PromoteMargin: 5 * time.Second},
		Log:      log,
		Met:      &metrics.Metrics{},
		fencer:   stubFencer{},
		resignCh: make(chan struct{}, 1),
	}
}

func dummyDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("mysql", "u:p@tcp(127.0.0.1:1)/x")
	if err != nil {
		t.Fatalf("sql.Open: %v", err)
	}
	return db
}

func TestPeerIsolatedNoPeerDSN(t *testing.T) {
	a := newTestAgent()
	ok, _, err := a.peerIsolated(context.Background(), mysqldb.Probe{}, time.Now())
	if !ok || err != nil {
		t.Fatalf("无对端时应直接放行, ok=%v err=%v", ok, err)
	}
}

// P0-1 回归用例：对端刚不可达时绝不放行，即使本机已经当 leader 很久。
func TestPeerIsolatedUnreachableShortWindow(t *testing.T) {
	a := newTestAgent()
	a.Peer = dummyDB(t)
	a.peerDownSince = time.Now() // 刚开始不可达
	ok, why, err := a.peerIsolated(context.Background(), mysqldb.Probe{}, time.Now())
	if ok || err != nil {
		t.Fatalf("连续不可达不足 margin 时不应放行, ok=%v why=%s err=%v", ok, why, err)
	}
}

func TestPeerIsolatedUnreachableLongEnough(t *testing.T) {
	a := newTestAgent()
	a.Peer = dummyDB(t)
	a.peerDownSince = time.Now().Add(-10 * time.Second)
	ok, why, err := a.peerIsolated(context.Background(), mysqldb.Probe{}, time.Now())
	if !ok || err != nil {
		t.Fatalf("连续不可达超过 margin 应放行, ok=%v why=%s err=%v", ok, why, err)
	}
	if why == "" {
		t.Fatalf("应给出放行原因")
	}
}

func TestPeerIsolatedWritableFenceFails(t *testing.T) {
	a := newTestAgent()
	a.Peer = dummyDB(t)
	a.fencer = stubFencer{err: context.DeadlineExceeded}
	ok, why, err := a.peerIsolated(context.Background(), mysqldb.Probe{OK: true, RO: false}, time.Now())
	if ok || err == nil {
		t.Fatalf("围栏失败必须返回错误, ok=%v why=%s err=%v", ok, why, err)
	}
}

func TestPeerIsolatedWritableButAlreadyReadOnly(t *testing.T) {
	a := newTestAgent()
	a.Peer = dummyDB(t)
	ok, why, err := a.peerIsolated(context.Background(), mysqldb.Probe{OK: true, RO: true}, time.Now())
	if !ok || err != nil {
		t.Fatalf("对端已只读应放行, ok=%v why=%s err=%v", ok, why, err)
	}
}

func TestResignIdempotent(t *testing.T) {
	a := newTestAgent()
	a.Cfg.SelfDownGrace = 15 * time.Second
	a.leaderSelf.Store(true)
	a.Resign("test")
	if a.leaderSelf.Load() {
		t.Fatalf("resign 后 leaderSelf 应为 false")
	}
	select {
	case <-a.ResignCh():
	default:
		t.Fatalf("应发送一趟让位信号")
	}
	// 第二次不应再有信号
	a.Resign("test2")
	select {
	case <-a.ResignCh():
		t.Fatalf("重复 resign 不应再发信号")
	default:
	}
	if a.NoCampaignUntil().Load() <= time.Now().UnixNano() {
		t.Fatalf("应设置冷静期")
	}
}

// P0-1 回归：写探针连续失败必须让位，而不是继续攥着租约让写入口 503。
func TestWriteFailureDrivesResign(t *testing.T) {
	a := newTestAgent()
	a.Cfg.WriteProbeFailLimit = 3
	a.Cfg.SelfDownGrace = 15 * time.Second
	a.leaderSelf.Store(true)
	for i := 0; i < 3; i++ {
		a.writeFailCount++
	}
	if !ShouldResignOnWriteFailure(a.writeFailCount, a.Cfg.WriteProbeFailLimit) {
		t.Fatalf("连续 3 次写失败应触发让位")
	}
	a.Resign("write_probe_failed_3x")
	if a.leaderSelf.Load() {
		t.Fatalf("让位后不应仍持有领导权")
	}
}

// P0-2 回归：提升真失败后要有退避，不能每 tick 反复围栏 + 反复提升。
func TestTryPromoteBackoff(t *testing.T) {
	a := newTestAgent()
	a.Cfg.PromoteRetryEvery = 5 * time.Second
	now := time.Now()
	a.nextPromoteAt = now.Add(3 * time.Second)
	if err := a.TryPromote(context.Background(), mysqldb.Probe{}, now); err == nil {
		t.Fatalf("退避期内不应进入提升流程")
	} else if err.Error() != "promote_backoff" {
		t.Fatalf("应直接返回 promote_backoff，实际: %v", err)
	}
}
