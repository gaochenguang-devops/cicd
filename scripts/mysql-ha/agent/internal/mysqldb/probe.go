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
	if !withRepl {
		return p
	}
	if m2, err := QueryOne(ctx, db, "SHOW REPLICA STATUS"); err == nil {
		p.Source = m2["Source_Host"]
		p.ReplIO = strings.Contains(m2["Replica_IO_Running"], "Yes")
		p.ReplSQL = strings.Contains(m2["Replica_SQL_Running"], "Yes")
		if v, ok := m2["Seconds_Behind_Source"]; ok && v != "" && v != "NULL" {
			if sec, err := strconv.ParseFloat(v, 64); err == nil {
				p.LagMs = int64(sec * 1000)
			}
		}
	}
	return p
}
