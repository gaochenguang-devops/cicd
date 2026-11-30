package agent

import (
	"testing"
	"time"

	"mysql-ha-agent/internal/mysqldb"
)

func TestPeerReplicaHealthyRequiresSource(t *testing.T) {
	self := "mysql-a"
	// 从旧源复制的"幽灵副本"：RO + ReplSQL 都满足，但不是从我这复制
	ghost := mysqldb.Probe{OK: true, RO: true, ReplSQL: true, Source: "mysql-b", LagMs: 0}
	if PeerReplicaHealthy(ghost, self) {
		t.Fatalf("复制源不是本机时不应判成健康副本")
	}
	real := mysqldb.Probe{OK: true, RO: true, ReplSQL: true, Source: self, LagMs: 0}
	if !PeerReplicaHealthy(real, self) {
		t.Fatalf("源匹配的副本应判为健康")
	}
	lagging := real
	lagging.LagMs = 4000
	if PeerReplicaHealthy(lagging, self) {
		t.Fatalf("滞后超过 3s 不应判成健康副本")
	}
	if PeerReplicaHealthy(mysqldb.Probe{}, self) {
		t.Fatalf("空探针不应判成健康副本")
	}
}

func TestSemisyncWantIgnoresLagButNotSource(t *testing.T) {
	self := "mysql-a"
	// 滞后大也要开半同步：宁可等 ACK，也不能放开丢失窗口
	lagging := mysqldb.Probe{OK: true, RO: true, ReplSQL: true, Source: self, LagMs: 60000}
	if !SemisyncWant(lagging, self) {
		t.Fatalf("源正确时即使滞后也应开半同步")
	}
	ghost := mysqldb.Probe{OK: true, RO: true, ReplSQL: true, Source: "mysql-b"}
	if SemisyncWant(ghost, self) {
		t.Fatalf("复制源不是本机时不能开半同步（等不到 ACK，只会空等 3s）")
	}
	if SemisyncWant(mysqldb.Probe{OK: true, RO: true, ReplSQL: false, Source: self}, self) {
		t.Fatalf("SQL 线程未运行时不能开半同步")
	}
}

func TestShouldBlockPromotion(t *testing.T) {
	// 门禁的硬阻塞只能用在"隔离尚未确认"的场景：
	// 隔离已确认（isolated=true）时再阻塞，结果就是两台都只读（演练 5 实测踩过）。
	if ShouldBlockPromotion(true, true) {
		t.Fatalf("门禁允许 + 已隔离：不应阻塞")
	}
	if ShouldBlockPromotion(false, true) {
		t.Fatalf("隔离已确认时门禁命中也不能阻塞，否则写入口全断")
	}
	if !ShouldBlockPromotion(false, false) {
		t.Fatalf("隔离未确认时应该阻塞，避免带着未知风险提升")
	}
	if ShouldBlockPromotion(true, false) {
		t.Fatalf("门禁允许时不应阻塞")
	}
}

func TestShouldResignOnWriteFailure(t *testing.T) {
	if ShouldResignOnWriteFailure(2, 3) {
		t.Fatalf("未达阈值不应让位")
	}
	if !ShouldResignOnWriteFailure(3, 3) {
		t.Fatalf("达到阈值必须让位，否则 leader 攥着租约写入口永久 503")
	}
	// limit 传 0 时按默认 3 处理，不能变成"一次失败就让位"
	if ShouldResignOnWriteFailure(1, 0) {
		t.Fatalf("limit=0 应按默认 3，而不是一次失败就让位")
	}
}

func TestShouldAbandonPromotion(t *testing.T) {
	if ShouldAbandonPromotion(10*time.Second, 15*time.Second) {
		t.Fatalf("未到冷静期不应放弃领导权")
	}
	if !ShouldAbandonPromotion(20*time.Second, 15*time.Second) {
		t.Fatalf("卡住超过冷静期应放弃领导权")
	}
	if ShouldAbandonPromotion(1*time.Second, 0) {
		t.Fatalf("grace=0 应按默认 15s")
	}
}
