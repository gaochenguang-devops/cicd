package agent

import (
	"context"
	"fmt"
	"sort"
	"strings"

	"mysql-ha-agent/internal/mysqldb"
)

// ConsistencyInput 是"本机作为副本"的一致性判定输入（纯数据，便于单测）。
type ConsistencyInput struct {
	ReplIO   bool
	ReplSQL  bool
	IOError  string
	SQLError string

	SelfExecuted   string
	LeaderExecuted string // 空 = 未知（leader 未确定或对端读不到），此时跳过 GTID 校验
	RetrievedGtid  string
	SelfUUID       string
	LeaderUUID     string
}

// ConsistencyReport 是一次一致性判定的结果。
//
// Diverge 非空表示"与主库账本对不上"，读流量必须立刻摘掉——脏副本继续服务
// 读请求，比让它 503 危险得多。
type ConsistencyReport struct {
	Diverge     string   // 非空即不一致，直接作为 /health/ro 的拒绝原因
	ErrantUUIDs []string // 集合中出现的主库/本机之外 uuid
	GapTx       int64    // 已收到但未执行的事务数（观察项，不参与拒绝）
	IOFatal     bool
	SQLFatal    bool
}

// CheckConsistency 判定副本是否"可信"。
//
// 只检查能明确判定为故障的三类，避免把"Last_SQL_Error 是历史残留但线程已恢复"
// 这类正常态误判成故障：
//  1. 复制线程停住且带有错误文本；
//  2. 本机 gtid_executed 不是主库的子集（存在 errant transaction）；
//  3. 集合里出现第三个 server_uuid（有人绕过复制写过副本）。
func CheckConsistency(in ConsistencyInput) ConsistencyReport {
	r := ConsistencyReport{}
	// 1. 线程停 + 有错误文本才算致命；线程在跑时 Last_Error 可能只是历史残留
	if !in.ReplIO && strings.TrimSpace(in.IOError) != "" {
		r.IOFatal = true
	}
	if !in.ReplSQL && strings.TrimSpace(in.SQLError) != "" {
		r.SQLFatal = true
	}

	// 2/3. GTID 账本比对（leader 账本未知时跳过，宁可放过也不误杀）
	if in.LeaderExecuted != "" && in.SelfExecuted != "" {
		selfSet := mysqldb.GTIDUUIDs(in.SelfExecuted)
		leaderSet := mysqldb.GTIDUUIDs(in.LeaderExecuted)
		// errant 的定义：本机有、主库完全没有的 uuid。
		// 注意不能用"必须只含本机+主库 uuid"来判——集群历史里合法的旧主 uuid
		// （快照引入的 39457c71 这类）两边都有，那种不是 errant。
		for uuid := range selfSet {
			if _, ok := leaderSet[uuid]; !ok {
				r.ErrantUUIDs = append(r.ErrantUUIDs, uuid)
			}
		}
		sort.Strings(r.ErrantUUIDs)

		if len(r.ErrantUUIDs) > 0 {
			r.Diverge = fmt.Sprintf("errant_uuid:%s", strings.Join(r.ErrantUUIDs, ","))
		} else if ok, msg := mysqldb.GTIDSubset(in.SelfExecuted, in.LeaderExecuted); !ok {
			r.Diverge = "gtid_not_subset: " + msg
		}
	}

	// 已收未执行的积压量：只观测（正常瞬态），不作为拒绝依据
	if in.RetrievedGtid != "" && in.SelfExecuted != "" {
		r.GapTx = mysqldb.GTIDGapCount(in.RetrievedGtid, in.SelfExecuted)
	}
	return r
}

// RefreshConsistency 在非 leader 分支每轮调用，把一致性结论写进 Agent 状态，
// 并在"Diverge 由空变非空"时归档一次事件（避免每秒刷事件）。
func (a *Agent) RefreshConsistency(ctx context.Context, self, peer mysqldb.Probe) ConsistencyReport {
	in := ConsistencyInput{
		ReplIO: self.ReplIO, ReplSQL: self.ReplSQL,
		IOError: self.LastIOError, SQLError: self.LastSQLError,
		SelfExecuted: self.GtidExecuted, RetrievedGtid: self.RetrievedGtid,
		SelfUUID: self.ServerUUID, LeaderUUID: peer.ServerUUID,
	}
	// leader 账本只在对端确实是当前 leader 时才可信
	if a.leaderVal != "" && a.leaderVal != a.Cfg.Node && peer.OK {
		in.LeaderExecuted = peer.GtidExecuted
	}
	r := CheckConsistency(in)
	if r.Diverge != a.lastDiverge {
		if r.Diverge != "" && a.Events != nil {
			a.Events.Emit(ctx, "consistency_violation", map[string]any{
				"node": a.Cfg.Node, "detail": r.Diverge,
				"self_gtid": truncate(self.GtidExecuted, 200),
				"leader_gtid": truncate(peer.GtidExecuted, 200),
			})
			a.Log.Error("副本一致性异常，摘除读流量", "detail", r.Diverge)
			a.Met.ConsistencyViolation.Add(1)
		} else if r.Diverge == "" && a.lastDiverge != "" {
			a.Log.Warn("副本一致性恢复")
		}
		a.lastDiverge = r.Diverge
	}
	a.Met.GtidGapTx.Store(r.GapTx)
	return r
}

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "..."
}
