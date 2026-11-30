// Package model 定义 Agent 对外暴露的状态快照。
//
// Snapshot 会被 /status、/health/rw、/health/ro 直接序列化，字段名保持与
// 设计稿 §4.5 一致，避免破坏 HAProxy httpchk 之外的运维习惯。
package model

import "time"

// 状态机取值
const (
	StateInit      = "INIT"
	StateHealthy   = "HEALTHY"
	StateDegraded  = "DEGRADED"
	StateSuspect   = "SUSPECT"
	StateFailover  = "FAILOVER"
	StateDemoting  = "DEMOTING"
	StateReplica   = "REPLICA"
	StateRecovering = "RECOVERING"
	StateFrozen    = "FROZEN"
	StateSplitBrain = "SPLIT_BRAIN"
)

// 角色
const (
	RoleMaster  = "master"
	RoleReplica = "replica"
	RoleUnknown = "unknown"
)

// Snapshot 是一次 tick 的完整判定结果。生成后不再修改（copy-on-write），
// HTTP handler 只读。
type Snapshot struct {
	At       time.Time `json:"-"`
	AtText   string    `json:"at"`
	Node     string    `json:"node"`
	Role     string    `json:"role"`
	State    string    `json:"state"`
	Leader   string    `json:"leader"`
	LeaderIsSelf bool  `json:"leader_is_self"`
	Epoch    int64     `json:"epoch"`

	MySQLProbeOK  bool   `json:"mysql_probe_ok"`
	ReadOnly      bool   `json:"read_only"`
	SuperReadOnly bool   `json:"super_read_only"`
	ReplIO        bool   `json:"repl_io"`
	ReplSQL       bool   `json:"repl_sql"`
	SourceHost    string `json:"source_host"`
	LagMs         int64  `json:"lag_ms"`

	// 一致性面（V1.3）：错误文本原样保留，便于排障；
	// GtidDiverge 非空表示与主库账本对不上，/health/ro 必须拒绝。
	ReplIOError  string `json:"repl_io_error,omitempty"`
	ReplSQLError string `json:"repl_sql_error,omitempty"`
	GtidDiverge  string `json:"gtid_diverge,omitempty"`
	GtidGap      int64  `json:"gtid_gap_tx"`
	ErrantUUIDs  int    `json:"errant_uuid_count"`

	PeerOK        bool  `json:"peer_ok"`
	PeerReadOnly  bool  `json:"peer_read_only"`
	PeerReplicaOK bool  `json:"peer_replica_ok"`
	PeerDownMs    int64 `json:"peer_down_ms"`

	WriteProbeOKAt string `json:"write_probe_at"`
	SemisyncOn     bool   `json:"semisync_on"`
	Frozen         bool   `json:"frozen"`

	Reasons []string `json:"reasons,omitempty"`
}

// Clone 返回一个深拷贝，用于在响应里追加原因而不污染共享快照（P1-6）。
func (s *Snapshot) Clone() *Snapshot {
	if s == nil {
		return nil
	}
	c := *s
	if len(s.Reasons) > 0 {
		c.Reasons = make([]string, len(s.Reasons), len(s.Reasons)+4)
		copy(c.Reasons, s.Reasons)
	}
	return &c
}

// WithReasons 返回追加了原因的新快照副本。
func (s *Snapshot) WithReasons(reasons ...string) *Snapshot {
	c := s.Clone()
	if c == nil {
		return &Snapshot{Reasons: reasons}
	}
	c.Reasons = append(c.Reasons, reasons...)
	return c
}
