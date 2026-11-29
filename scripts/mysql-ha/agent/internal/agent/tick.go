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
			} else {
				// 提升成功，本机已可写
				self.RO, self.SRO = false, false
			}
		}
		if state == "" {
			if peer.OK && peer.RO && peer.ReplSQL {
				state = model.StateHealthy
			} else {
				state = model.StateDegraded
			}
			a.WriteProbeIfNeed(ctx)
			a.SemisyncManage(ctx, peer)
		}

	// ── 非 leader
	default:
		if self.RO {
			state = model.StateReplica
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

		PeerOK: peer.OK, PeerReadOnly: peer.RO,
		PeerReplicaOK: peer.OK && peer.RO && peer.ReplSQL && peer.LagMs <= 3000,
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
// 成功刷新 writeOKAt；失败保持旧值，让 /health/rw 因 stale 而拒绝。
func (a *Agent) WriteProbeIfNeed(ctx context.Context) {
	if !a.writeOKAt.IsZero() && time.Since(a.writeOKAt) < a.Cfg.WriteProbe {
		return
	}
	if err := mysqldb.WriteProbe(ctx, a.Self); err == nil {
		a.writeOKAt = time.Now()
	}
}

// SemisyncManage 按对端是否"健康副本"切换半同步。
// 单副本场景下对端不健康时必须关掉半同步，否则本机会被自己的 ACK 等待卡死。
func (a *Agent) SemisyncManage(ctx context.Context, peer mysqldb.Probe) {
	want := peer.OK && peer.RO && peer.ReplSQL
	if want == a.semisyncOn {
		return
	}
	if err := mysqldb.SetSemisync(ctx, a.Self, want); err == nil {
		a.semisyncOn = want
		a.Log.Info("半同步切换", "on", want, "peer_healthy", want)
	}
}
