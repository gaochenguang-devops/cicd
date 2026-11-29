package agent

import (
	"context"
	"fmt"
	"strings"
	"time"

	"mysql-ha-agent/internal/mysqldb"
)

// TryPromote 是"本机持有领导权但仍是只读"时的唯一提升入口。
//
// 顺序：对端隔离 → 频次门禁 → 二次确认 → 提升 → 记录。
// 任一环节不满足都只返回错误，不改变本机可写状态（fail-closed）。
func (a *Agent) TryPromote(ctx context.Context, peer mysqldb.Probe, now time.Time) error {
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

	// 2. 频次门禁（cooldown + 每小时上限，P1-5）
	rev, ok, reason := a.Gate.TryAcquire(ctx)
	if !ok {
		// 紧急放行：冷却期内但"对端已连续不可达超过 2 个 margin"，
		// 说明集群只剩自己，继续等冷却只会延长写不可用。
		emergency := !a.peerDownSince.IsZero() && now.Sub(a.peerDownSince) >= 2*a.Cfg.PromoteMargin
		if strings.HasPrefix(reason, "cooldown") && emergency {
			a.Log.Warn("冷却期紧急提升（对端已长时间不可达）", "reason", reason)
			if a.Events != nil {
				a.Events.Emit(ctx, "cooldown_bypass", map[string]any{"reason": reason})
			}
		} else {
			a.Met.GateBlocked.Add(1)
			return fmt.Errorf("gate_blocked: %s", reason)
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
		if a.Events != nil {
			a.Events.Emit(ctx, "promote_failed", map[string]any{"err": err.Error()})
		}
		return fmt.Errorf("promote: %w", err)
	}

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
			a.Log.Warn("软围栏成功，对端已确认只读")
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
