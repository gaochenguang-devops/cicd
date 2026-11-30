package agent

import (
	"context"
	"fmt"
	"time"

	"mysql-ha-agent/internal/mysqldb"
)

// TryPromote 是"本机持有领导权但仍是只读"时的唯一提升入口。
//
// 顺序：对端隔离 → 频次门禁 → 二次确认 → 提升 → 记录。
// 任一环节不满足都只返回错误，不改变本机可写状态（fail-closed）。
func (a *Agent) TryPromote(ctx context.Context, peer mysqldb.Probe, now time.Time) error {
	// 0. 退避：上一次提升真失败了（不是被门禁挡住），先歇一会再试，
	// 避免每 tick 反复围栏 + 反复失败把对端和 etcd 打满。
	if !a.nextPromoteAt.IsZero() && now.Before(a.nextPromoteAt) {
		return fmt.Errorf("promote_backoff")
	}

	// 1. 对端是否已经被隔离（只读 / 连续不可达 / 围栏成功）
	isolated, why, ferr := a.peerIsolated(ctx, peer, now)
	if !isolated {
		if ferr != nil {
			// 围栏失败：对端仍可写且压不住 → 双主风险，进入 FROZEN 并让位
			a.frozen.Store(true)
			a.Met.FenceFailed.Add(1)
			a.Resign("fence_failed")
			return fmt.Errorf("fence_failed: %v", ferr)
		}
		return fmt.Errorf("fence_pending: %s", why)
	}

	// 2. 频次门禁（cooldown + 每小时上限）
	// 只做"记录与告警"：隔离已确认时提升不会双写，此时若按频次拒绝，
	// 结果就是两台都只读、写入口全断，还会互相让位乒乓（演练 5 实测踩到过）。
	rev, ok, reason := a.Gate.TryAcquire(ctx)
	if !ok {
		a.Met.GateBypassed.Add(1)
		a.Log.Warn("频次门禁命中但放行（对端隔离已确认，阻塞等于停机）", "reason", reason, "fence", why)
		if a.Events != nil {
			a.Events.Emit(ctx, "gate_bypass", map[string]any{"reason": reason, "fence": why})
		}
	}

	// 3. 提升前二次确认（P0-4）：对端必须此刻确实只读，或确实连续不可达
	if a.Peer != nil {
		confirm := mysqldb.ProbeMySQL(ctx, a.Peer, false)
		if confirm.OK && !confirm.RO {
			return fmt.Errorf("peer_confirmed_writable")
		}
		if !confirm.OK && (a.peerDownSince.IsZero() || now.Sub(a.peerDownSince) < a.Cfg.PromoteMargin) {
			return fmt.Errorf("peer_confirmation_short")
		}
	}

	// 4. 真正提升（内含写探针，失败会自动回退只读）
	if err := mysqldb.Promote(ctx, a.Self); err != nil {
		a.Met.PromoteFailed.Add(1)
		a.promoteFailCount++
		a.nextPromoteAt = now.Add(a.Cfg.PromoteRetryEvery)
		if a.Events != nil {
			a.Events.Emit(ctx, "promote_failed", map[string]any{"err": err.Error(), "attempt": a.promoteFailCount})
		}
		// 连续失败说明这台机器暂时提不起来（写路径坏、metadata 坏…），
		// 继续攥着租约只会让写入口一直 503，放弃领导权让对端试。
		if a.promoteFailCount >= a.Cfg.PromoteFailLimit {
			a.Log.Error("提升连续失败，放弃领导权", "attempts", a.promoteFailCount)
			a.Resign(fmt.Sprintf("promote_failed_%dx", a.promoteFailCount))
			if a.Events != nil {
				a.Events.Emit(ctx, "promote_abandoned", map[string]any{"attempts": a.promoteFailCount})
			}
		}
		return fmt.Errorf("promote: %w", err)
	}

	a.promoteFailCount = 0
	a.nextPromoteAt = time.Time{}
	a.epoch++
	a.writeOKAt = time.Now()
	a.Met.PromoteTotal.Add(1)
	a.Met.FailoverTotal.Add(1)
	if err := a.Gate.Commit(ctx, rev); err != nil {
		a.Log.Warn("切主记录写入失败（不影响本次提升）", "err", err)
	}
	if a.Events != nil {
		a.Events.Emit(ctx, "promote", map[string]any{"epoch": a.epoch, "fence": why})
	}
	a.Log.Info("已提升为主库", "epoch", a.epoch, "fence", why)
	return nil
}

// peerIsolated 判断对端是否已经不构成双写威胁。
// 返回 (已隔离, 原因, 围栏错误)。
func (a *Agent) peerIsolated(ctx context.Context, peer mysqldb.Probe, now time.Time) (bool, string, error) {
	if a.Peer == nil {
		return true, "no_peer_dsn", nil
	}
	if peer.OK {
		if peer.RO {
			return true, "peer_read_only", nil
		}
		// 对端仍可写：执行围栏
		a.Met.FenceTotal.Add(1)
		if err := a.Fencer().Fence(ctx); err != nil {
			return false, "fence_error", err
		}
		p2 := mysqldb.ProbeMySQL(ctx, a.Peer, false)
		if p2.OK && p2.RO {
			a.Log.Warn("软围栏成功，对端已确认只读（且活跃事务已排空）")
			// 留证：记录围栏时刻对端的 gtid_executed，回归时与子集校验对照
			if a.Events != nil {
				ev := map[string]any{"fence": "sql"}
				if g, err := mysqldb.GTIDExecuted(ctx, a.Peer); err == nil {
					ev["peer_gtid"] = g
				}
				a.Events.Emit(ctx, "fenced", ev)
			}
			return true, "fenced", nil
		}
		return false, "fence_ineffective", fmt.Errorf("围栏后对端仍可写")
	}
	// 对端不可达：必须"连续不可达"满 PROMOTE_MARGIN 才允许无围栏提升
	if !a.peerDownSince.IsZero() && now.Sub(a.peerDownSince) >= a.Cfg.PromoteMargin {
		return true, fmt.Sprintf("peer_unreachable_%ds", int(now.Sub(a.peerDownSince).Seconds())), nil
	}
	return false, "peer_unreachable_too_short", nil
}
