// Package metrics 提供 Prometheus 文本格式的指标集合（P1-7）。
//
// 计数器只增不减，用 atomic.Int64；gauge 由 tick 每轮写入。
package metrics

import (
	"fmt"
	"io"
	"sync/atomic"
	"time"

	"mysql-ha-agent/internal/model"
)

// Metrics 是进程级指标注册表。
type Metrics struct {
	// counters
	FailoverTotal   atomic.Int64 // 一次成功切主计一次
	PromoteTotal    atomic.Int64
	PromoteFailed   atomic.Int64
	FenceTotal      atomic.Int64
	FenceFailed     atomic.Int64
	ResignTotal     atomic.Int64
	GateBlocked     atomic.Int64
	GateBypassed    atomic.Int64
	EventsTotal     atomic.Int64
	LeaseLostTotal  atomic.Int64
	SplitBrainTotal atomic.Int64
	TickPanicTotal  atomic.Int64
	ConsistencyViolation atomic.Int64

	// gauges（由 tick 写）
	SnapshotAgeMs   atomic.Int64
	SelfProbeMs     atomic.Int64
	PeerProbeMs     atomic.Int64
	WriteProbeAgeMs atomic.Int64
	LeaseRemainSec  atomic.Int64
	PeerDownMs      atomic.Int64
	GtidGapTx       atomic.Int64
	StateCode       atomic.Int64 // 状态字符串的哈希不稳定，这里只用来做简单变化检测
}

// Render 输出 Prometheus exposition 文本。
func (m *Metrics) Render(w io.Writer, s *model.Snapshot) {
	b := func(v bool) int {
		if v {
			return 1
		}
		return 0
	}
	// 快照相关 gauge
	if s != nil {
		fmt.Fprintf(w, "ha_agent_snapshot_age_seconds %d\n", int64(time.Since(s.At).Seconds()))
		fmt.Fprintf(w, "ha_agent_mysql_up{node=%q} %d\n", s.Node, b(s.MySQLProbeOK))
		fmt.Fprintf(w, "ha_agent_read_only{node=%q} %d\n", s.Node, b(s.ReadOnly))
		fmt.Fprintf(w, "ha_agent_leader{node=%q} %d\n", s.Node, b(s.LeaderIsSelf))
		fmt.Fprintf(w, "ha_agent_lag_ms{node=%q} %d\n", s.Node, s.LagMs)
		fmt.Fprintf(w, "ha_agent_epoch{node=%q} %d\n", s.Node, s.Epoch)
		fmt.Fprintf(w, "ha_agent_frozen{node=%q} %d\n", s.Node, b(s.Frozen))
		fmt.Fprintf(w, "ha_agent_semisync_on{node=%q} %d\n", s.Node, b(s.SemisyncOn))
		fmt.Fprintf(w, "ha_agent_peer_up{node=%q} %d\n", s.Node, b(s.PeerOK))
		fmt.Fprintf(w, "ha_agent_gtid_gap_tx{node=%q} %d\n", s.Node, s.GtidGap)
		fmt.Fprintf(w, "ha_agent_errant_uuid_count{node=%q} %d\n", s.Node, s.ErrantUUIDs)
		fmt.Fprintf(w, "ha_agent_replica_error{node=%q} %d\n", s.Node, b(s.ReplIOError != "" || s.ReplSQLError != ""))
		fmt.Fprintf(w, "ha_agent_gtid_diverge{node=%q} %d\n", s.Node, b(s.GtidDiverge != ""))
	}

	// 通用 gauge
	fmt.Fprintf(w, "ha_agent_self_probe_latency_ms %d\n", m.SelfProbeMs.Load())
	fmt.Fprintf(w, "ha_agent_peer_probe_latency_ms %d\n", m.PeerProbeMs.Load())
	fmt.Fprintf(w, "ha_agent_write_probe_age_seconds %d\n", m.WriteProbeAgeMs.Load()/1000)
	fmt.Fprintf(w, "ha_agent_lease_remaining_seconds %d\n", m.LeaseRemainSec.Load())
	fmt.Fprintf(w, "ha_agent_peer_down_seconds %d\n", m.PeerDownMs.Load()/1000)

	// counters
	fmt.Fprintf(w, "ha_agent_failover_total %d\n", m.FailoverTotal.Load())
	fmt.Fprintf(w, "ha_agent_promote_total %d\n", m.PromoteTotal.Load())
	fmt.Fprintf(w, "ha_agent_promote_failed_total %d\n", m.PromoteFailed.Load())
	fmt.Fprintf(w, "ha_agent_fence_total %d\n", m.FenceTotal.Load())
	fmt.Fprintf(w, "ha_agent_fence_failed_total %d\n", m.FenceFailed.Load())
	fmt.Fprintf(w, "ha_agent_resign_total %d\n", m.ResignTotal.Load())
	fmt.Fprintf(w, "ha_agent_gate_blocked_total %d\n", m.GateBlocked.Load())
	fmt.Fprintf(w, "ha_agent_gate_bypassed_total %d\n", m.GateBypassed.Load())
	fmt.Fprintf(w, "ha_agent_events_total %d\n", m.EventsTotal.Load())
	fmt.Fprintf(w, "ha_agent_lease_lost_total %d\n", m.LeaseLostTotal.Load())
	fmt.Fprintf(w, "ha_agent_split_brain_total %d\n", m.SplitBrainTotal.Load())
	fmt.Fprintf(w, "ha_agent_tick_panic_total %d\n", m.TickPanicTotal.Load())
	fmt.Fprintf(w, "ha_agent_consistency_violation_total %d\n", m.ConsistencyViolation.Load())
}
