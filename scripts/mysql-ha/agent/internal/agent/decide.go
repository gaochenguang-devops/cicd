package agent

import (
	"time"

	"mysql-ha-agent/internal/mysqldb"
)

// 本文件集中放"纯判定"：只依赖入参，不碰 DB、不碰 Agent 字段，
// 便于单测覆盖 P0 那几条最容易写错的判定。

const peerLagToleranceMs int64 = 3000

// PeerReplicaHealthy 判断对端是不是"从我这里复制的健康副本"。
//
// 只看 RO + ReplSQL 是不够的：旧主降级后可能仍挂着一条指向旧源的复制链路，
// 相对旧源滞后为 0，但相对当前主库可能落后很多。必须比对复制源。
func PeerReplicaHealthy(peer mysqldb.Probe, self string) bool {
	return peer.OK && peer.RO && peer.ReplSQL &&
		peer.Source == self && peer.LagMs <= peerLagToleranceMs
}

// SemisyncWant 判断是否应该开半同步：只有对端确实是我的副本时才有 ACK 可等。
// 这里不把 lag 纳入条件——滞后大时更需要半同步兜住丢失窗口，频繁开关反而放大抖动。
func SemisyncWant(peer mysqldb.Probe, self string) bool {
	return peer.OK && peer.RO && peer.ReplSQL && peer.Source == self
}

// ShouldBlockPromotion 判断频次门禁是否可以作为"硬阻塞"。
//
// 结论：只有在对端隔离尚未确认时才允许阻塞。一旦对端已确认只读或连续不可达，
// 提升不可能造成双写；此时再拿 cooldown / 每小时上限拒绝，只会把集群
// 变成"两个节点都只读"——写入口全断，而且两边互相让位形成乒乓。
// 频次仍然记账并打指标/事件，用来告警"反复切主"，但不再决定可用性。
func ShouldBlockPromotion(gateOK, isolated bool) bool {
	return !gateOK && !isolated
}

// ShouldResignOnWriteFailure 连续写探针失败达到阈值即必须让位。
// 否则 leader 一直握着 etcd 租约，而写入口永远是 503（两个节点都不可写）。
func ShouldResignOnWriteFailure(count, limit int) bool {
	if limit <= 0 {
		limit = 3
	}
	return count >= limit
}

// ShouldAbandonPromotion 提升卡住超过冷静期，就应该放弃领导权让对端来试。
// 否则本机永远停在"持租约却只读"，写入口没人能接。
func ShouldAbandonPromotion(stuckFor, grace time.Duration) bool {
	if grace <= 0 {
		grace = 15 * time.Second
	}
	return stuckFor >= grace
}
