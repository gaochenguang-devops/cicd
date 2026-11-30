package agent

import (
	"context"
	"fmt"
	"time"

	"mysql-ha-agent/internal/model"
	"mysql-ha-agent/internal/mysqldb"
)

// Tick 执行一次完整判定：探测 → 状态机 → 发布快照 → 归档状态变化。
// 只允许被单个 goroutine 顺序调用。
func (a *Agent) Tick(ctx context.Context) {
	now := time.Now()

	t0 := now
	self := mysqldb.ProbeMySQL(ctx, a.Self, true)
	a.Met.SelfProbeMs.Store(time.Since(t0).Milliseconds())

	t1 := time.Now()
	peer := mysqldb.ProbeMySQL(ctx, a.Peer, true)
	a.Met.PeerProbeMs.Store(time.Since(t1).Milliseconds())

	// 连续失败计时（P0-1：围栏放行看"对端连续不可达"，而不是"我当 leader 多久"）
	if self.OK {
		a.selfDownSince = time.Time{}
		a.selfDownCount = 0
	} else {
		a.selfDownCount++
		if a.selfDownSince.IsZero() {
			a.selfDownSince = now
		}
	}
	if peer.OK {
		a.peerDownSince = time.Time{}
	} else if a.peerDownSince.IsZero() {
		a.peerDownSince = now
	}
	var peerDownMs int64
	if !a.peerDownSince.IsZero() {
		peerDownMs = now.Sub(a.peerDownSince).Milliseconds()
	}
	a.Met.PeerDownMs.Store(peerDownMs)

	if a.leaderFn != nil {
		a.leaderVal = a.leaderFn(ctx)
	}
	leader := a.leaderVal
	leaderSelf := a.leaderSelf.Load()

	state := ""
	var reasons []string
	var cons ConsistencyReport

	switch {
	// ── FROZEN：围栏失败后的安全态。强制只读并立刻让位（P0-3），
	// 否则 leader 攥着租约不放，写入口会永久不可用。
	case a.frozen.Load():
		_ = setReadOnly(ctx, a)
		a.Resign("frozen")
		state = model.StateFrozen
		reasons = []string{"frozen"}

	// ── 本机 mysqld 探测失败
	case !self.OK:
		state = model.StateSuspect
		reasons = []string{"mysql_probe_failed"}
		// P0-2：快路径——连续 N 次失败（默认 3 次 ≈3s）就 resign，
		// 让对端在租约到期后接管，而不是死等 15s。
		if leaderSelf && a.selfDownCount >= a.Cfg.SelfDownThreshold {
			a.Resign(fmt.Sprintf("mysql_down_%dx", a.selfDownCount))
		}

	// ── 可写但没领导权：分裂脑，立刻自降级
	case !leaderSelf && !self.RO:
		_ = setReadOnly(ctx, a)
		state = model.StateSplitBrain
		reasons = []string{"read_only=0_without_leadership"}
		a.Met.SplitBrainTotal.Add(1)
		a.Log.Error("未持领导权却可写，已强制自降级")

	// ── 持领导权
	case leaderSelf:
		if self.RO || self.SRO {
			// 刚拿到领导权或提升失败过，需要走一次"围栏 + 提升"
			if err := a.TryPromote(ctx, peer, now); err != nil {
				state = model.StateFailover
				reasons = []string{err.Error()}
				// P0-2 兜底：提升被门禁/对端挡住超过冷静期，就别攥着租约不放
				if a.promoteStuckSince.IsZero() {
					a.promoteStuckSince = now
				} else if ShouldAbandonPromotion(now.Sub(a.promoteStuckSince), a.Cfg.SelfDownGrace) {
					a.Log.Warn("提升长时间受阻，放弃领导权让对端尝试", "stuck_for", now.Sub(a.promoteStuckSince).String())
					a.Resign("promote_blocked")
					state = model.StateDemoting
				}
			} else {
				// 提升成功，本机已可写
				self.RO, self.SRO = false, false
				a.promoteStuckSince = time.Time{}
			}
		}
		if state == "" {
			if PeerReplicaHealthy(peer, a.Cfg.Node) {
				state = model.StateHealthy
			} else {
				state = model.StateDegraded
			}
			writeOK := a.WriteProbeIfNeed(ctx)
			a.SemisyncManage(ctx, peer)
			// P0-1：写探针连续失败 = 本机主库写不了，必须立刻降级让位，
			// 否则 leader 拿着租约、HAProxy 两个后端全 503，写入口永久断。
			if !writeOK && ShouldResignOnWriteFailure(a.writeFailCount, a.Cfg.WriteProbeFailLimit) {
				_ = setReadOnly(ctx, a)
				a.Log.Error("写探针连续失败，降级让位", "fails", a.writeFailCount)
				a.Resign(fmt.Sprintf("write_probe_failed_%dx", a.writeFailCount))
				state = model.StateDemoting
				reasons = []string{"write_probe_failed"}
			}
		}

	// ── 非 leader
	default:
		if self.RO {
			state = model.StateReplica
			cons = a.RefreshConsistency(ctx, self, peer)
			if cons.Diverge != "" {
				// 账本对不上：宁可让读入口 503，也不能把脏数据当"旧副本"服务出去
				state = model.StateDegraded
				reasons = []string{cons.Diverge}
			}
			if leader != "" && leader != a.Cfg.Node {
				if a.EnsureReplica(ctx, leader, self) && !self.ReplSQL {
					state = model.StateRecovering
				}
			}
		} else {
			_ = setReadOnly(ctx, a)
			state = model.StateDemoting
		}
	}
	if state == "" {
		state = model.StateInit
	}

	role := model.RoleUnknown
	switch {
	case !self.OK:
		role = model.RoleUnknown
	case self.RO:
		role = model.RoleReplica
	default:
		role = model.RoleMaster
	}

	writeAt := ""
	writeAge := time.Hour * 24
	if !a.writeOKAt.IsZero() {
		writeAt = a.writeOKAt.Format(time.RFC3339)
		writeAge = time.Since(a.writeOKAt)
	}
	a.Met.WriteProbeAgeMs.Store(writeAge.Milliseconds())
	a.Met.SnapshotAgeMs.Store(0)

	snap := &model.Snapshot{
		At: now, AtText: now.Format(time.RFC3339),
		Node: a.Cfg.Node, Role: role, State: state,
		Leader: leader, LeaderIsSelf: leaderSelf, Epoch: a.epoch,

		MySQLProbeOK: self.OK, ReadOnly: self.RO, SuperReadOnly: self.SRO,
		ReplIO: self.ReplIO, ReplSQL: self.ReplSQL,
		SourceHost: self.Source, LagMs: self.LagMs,
		ReplIOError:  self.LastIOError,
		ReplSQLError: self.LastSQLError,
		GtidDiverge:  cons.Diverge,
		GtidGap:      cons.GapTx,
		ErrantUUIDs:  len(cons.ErrantUUIDs),

		PeerOK: peer.OK, PeerReadOnly: peer.RO,
		PeerReplicaOK: PeerReplicaHealthy(peer, a.Cfg.Node),
		PeerDownMs:    peerDownMs,

		WriteProbeOKAt: writeAt,
		SemisyncOn:     a.semisyncOn,
		Frozen:         a.frozen.Load(),

		Reasons: reasons,
	}
	a.snap.Store(snap)

	// 状态跃迁归档（P1-9），只在变化时写，避免刷盘
	if state != a.lastState {
		if a.Events != nil {
			a.Events.Emit(ctx, "state_change", map[string]any{
				"from": a.lastState, "to": state,
				"epoch": a.epoch, "leader": leader,
				"role": role, "reasons": reasons,
			})
		}
		a.Log.Info("状态跃迁", "from", a.lastState, "to", state, "epoch", a.epoch, "leader", leader)
		a.lastState = state
	}
}

// WriteProbeIfNeed 按 WRITE_PROBE_SEC 节流执行写探针。
// 返回"当前写路径是否健康"：成功刷新 writeOKAt 并清零失败计数；
// 失败累加 writeFailCount，让 /health/rw 因 stale 而拒绝，同时驱动让位判定。
func (a *Agent) WriteProbeIfNeed(ctx context.Context) bool {
	if !a.writeOKAt.IsZero() && time.Since(a.writeOKAt) < a.Cfg.WriteProbe && a.writeFailCount == 0 {
		return true
	}
	if err := mysqldb.WriteProbe(ctx, a.Self); err != nil {
		a.writeFailCount++
		a.Log.Warn("写探针失败", "err", err, "consecutive", a.writeFailCount)
		return false
	}
	a.writeOKAt = time.Now()
	a.writeFailCount = 0
	return true
}

// SemisyncManage 按对端是否真的是"我的健康副本"切换半同步。
//
// P0-3：绝不能用内存里的 semisyncOn 当真相——my.cnf 里 source_enabled 启动即 ON，
// 而 Agent 的零值是 false，两边一旦不一致就会出现"以为关了、其实还开着"的
// 3s 空转（wait_for_replica_count=1 + timeout=3000）。这里每轮读服务器实际值。
func (a *Agent) SemisyncManage(ctx context.Context, peer mysqldb.Probe) {
	want := SemisyncWant(peer, a.Cfg.Node)
	actual, err := mysqldb.SemisyncEnabled(ctx, a.Self)
	if err != nil {
		return
	}
	a.semisyncOn = actual
	if actual == want {
		return
	}
	if err := mysqldb.SetSemisync(ctx, a.Self, want); err == nil {
		a.semisyncOn = want
		a.Log.Info("半同步切换", "on", want, "peer_source", peer.Source)
	}
}
