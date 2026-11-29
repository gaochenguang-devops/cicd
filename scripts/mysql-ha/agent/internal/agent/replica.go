package agent

import (
	"context"
	"time"

	"mysql-ha-agent/internal/mysqldb"
)

// EnsureReplica 维护"本机 → leader"的复制链路，5s 节流。
//
// 建链前先做 GTID 一致性校验（P2-13）：本机执行过的事务必须都存在于新主，
// 否则说明旧主带着 errant transaction 回归，直接挂回会把脏数据带进集群。
func (a *Agent) EnsureReplica(ctx context.Context, leader string, self mysqldb.Probe) bool {
	if a.Self == nil {
		return false
	}
	// 已指向正确源且链路在跑，不需要重建
	if self.Source == leader && (self.ReplIO || self.ReplSQL) {
		return true
	}
	if time.Since(a.lastReplTry) < 5*time.Second {
		return false
	}
	a.lastReplTry = time.Now()

	if a.Peer != nil {
		if ok, msg := a.checkGTID(ctx); !ok {
			a.Log.Error("GTID 校验未通过，拒绝挂回集群", "detail", msg, "leader", leader)
			if a.Events != nil {
				a.Events.Emit(ctx, "gtid_mismatch", map[string]any{"detail": msg, "leader": leader})
			}
			return false
		}
	}

	if err := mysqldb.EnsureReplica(ctx, a.Self, leader, a.Cfg.ReplUser, a.Cfg.ReplPass); err != nil {
		a.Log.Warn("建链失败", "err", err, "leader", leader)
		return false
	}
	a.Log.Info("已建立复制链路", "leader", leader)
	return true
}

// checkGTID 校验 本机 gtid_executed ⊆ 对端 gtid_executed。
// 任一侧读不到时放行（否则网络抖动会导致永久无法恢复），只在确证 errant 时拒绝。
func (a *Agent) checkGTID(ctx context.Context) (bool, string) {
	selfG, err := mysqldb.GTIDExecuted(ctx, a.Self)
	if err != nil {
		return true, ""
	}
	peerG, err := mysqldb.GTIDExecuted(ctx, a.Peer)
	if err != nil {
		return true, ""
	}
	return mysqldb.GTIDSubset(selfG, peerG)
}
