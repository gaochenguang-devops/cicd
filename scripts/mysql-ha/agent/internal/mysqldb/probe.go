package mysqldb

import (
	"context"
	"database/sql"
	"strconv"
	"strings"
)

// Probe 是本机/对端 MySQL 的最小健康视图。
type Probe struct {
	OK      bool
	RO      bool
	SRO     bool
	ReplIO  bool
	ReplSQL bool
	Source  string
	LagMs   int64

	// 一致性相关（V1.3）：复制错误面与 GTID 账本
	ServerUUID  string
	GtidExecuted string
	RetrievedGtid string
	LastIOError  string
	LastSQLError string
}

// ProbeMySQL 采集 read_only / 复制状态。withRepl=false 时跳过 SHOW REPLICA STATUS
// （对端只做围栏判定用，省一次查询）。
func ProbeMySQL(ctx context.Context, db *sql.DB, withRepl bool) Probe {
	p := Probe{}
	if db == nil {
		return p
	}
	m, err := QueryOne(ctx, db, "SELECT @@global.read_only AS ro, @@global.super_read_only AS sro")
	if err != nil {
		return p
	}
	p.OK = true
	p.RO = m["ro"] == "1"
	p.SRO = m["sro"] == "1"
	if m2, err := QueryOne(ctx, db, "SELECT @@global.server_uuid AS u, @@global.gtid_executed AS g"); err == nil {
		p.ServerUUID = m2["u"]
		p.GtidExecuted = strings.TrimSpace(m2["g"])
	}
	if !withRepl {
		return p
	}
	if m3, err := QueryOne(ctx, db, "SHOW REPLICA STATUS"); err == nil {
		p.Source = m3["Source_Host"]
		p.ReplIO = strings.Contains(m3["Replica_IO_Running"], "Yes")
		p.ReplSQL = strings.Contains(m3["Replica_SQL_Running"], "Yes")
		p.LastIOError = nullish(m3["Last_IO_Error"])
		p.LastSQLError = nullish(m3["Last_SQL_Error"])
		p.RetrievedGtid = nullish(strings.TrimSpace(m3["Retrieved_Gtid_Set"]))
		if v, ok := m3["Seconds_Behind_Source"]; ok && v != "" && v != "NULL" {
			if sec, err := strconv.ParseFloat(v, 64); err == nil {
				p.LagMs = int64(sec * 1000)
			}
		}
	}
	return p
}

// nullish 把 MySQL 的 NULL/空串统一成空字符串，避免把 "NULL" 当错误文本。
func nullish(s string) string {
	s = strings.TrimSpace(s)
	if s == "NULL" || s == "<null>" {
		return ""
	}
	return s
}
