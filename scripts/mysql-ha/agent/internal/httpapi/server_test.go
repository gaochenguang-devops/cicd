package httpapi

import (
	"testing"
	"time"

	"mysql-ha-agent/internal/config"
	"mysql-ha-agent/internal/model"
)

func baseReplica() *model.Snapshot {
	return &model.Snapshot{
		At: time.Now(), Node: "mysql-a", Role: model.RoleReplica,
		State: model.StateReplica, Leader: "mysql-b",
		MySQLProbeOK: true, ReadOnly: true, SuperReadOnly: true,
		ReplIO: true, ReplSQL: true, SourceHost: "mysql-b", LagMs: 0,
	}
}

func cfgOK() config.Config {
	return config.Config{SnapshotMaxAge: 5 * time.Second}
}

// 干净副本：必须放行。
func TestROVerdictCleanReplica(t *testing.T) {
	if r := roVerdict(baseReplica(), cfgOK()); len(r) != 0 {
		t.Fatalf("干净副本不该被拒绝: %v", r)
	}
}

// GTID 账本对不上：必须摘读（V1.3 的核心安全路径）。
func TestROVerdictDeniesGtidDiverge(t *testing.T) {
	s := baseReplica()
	s.GtidDiverge = "errant_uuid:90ca1862-xxxx"
	r := roVerdict(s, cfgOK())
	if len(r) != 1 || r[0] != s.GtidDiverge {
		t.Fatalf("应原样返回 diverge 原因，实际 %v", r)
	}
}

// SQL 线程停 + 错误文本：必须摘读；线程在跑时带历史错误文本不应摘。
func TestROVerdictReplicaError(t *testing.T) {
	s := baseReplica()
	s.ReplSQL, s.ReplSQLError = false, "Error 1032 Can't find record"
	if r := roVerdict(s, cfgOK()); len(r) != 1 || r[0] != "replica_sql_error" {
		t.Fatalf("应报 replica_sql_error，实际 %v", r)
	}

	s = baseReplica()
	s.ReplSQLError = "Error 1032 Can't find record" // 线程已恢复，只是残留文本
	if r := roVerdict(s, cfgOK()); len(r) != 0 {
		t.Fatalf("线程在跑时不该因残留文本拒绝: %v", r)
	}
}

// 主库有健康副本 → 读流量应让出去。
func TestROVerdictMasterWithHealthyReplica(t *testing.T) {
	s := baseReplica()
	s.ReadOnly, s.SuperReadOnly, s.Role = false, false, model.RoleMaster
	s.PeerReplicaOK = true
	if r := roVerdict(s, cfgOK()); len(r) != 1 || r[0] != "has_healthy_replica" {
		t.Fatalf("应报 has_healthy_replica，实际 %v", r)
	}
	s.PeerReplicaOK = false
	if r := roVerdict(s, cfgOK()); len(r) != 0 {
		t.Fatalf("无健康副本时主库应接管读: %v", r)
	}
}
