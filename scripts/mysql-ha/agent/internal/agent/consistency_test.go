package agent

import (
	"strings"
	"testing"
)

const (
	uuidLeader = "39457c71-ebfc-11f1-a8ba-42fbfbc20344"
	uuidSelf   = "3945dcd6-ebfc-11f1-8aca-32c4571ea7a1"
	uuidAlien  = "90ca1862-0000-0000-0000-000000000000"
)

// 正常副本：本机集合是主库子集、只有两个已知 uuid → 必须判 OK。
func TestConsistencyClean(t *testing.T) {
	r := CheckConsistency(ConsistencyInput{
		ReplIO: true, ReplSQL: true,
		SelfExecuted:   uuidLeader + ":1-587," + uuidSelf + ":1-15",
		LeaderExecuted: uuidLeader + ":1-587," + uuidSelf + ":1-16",
		SelfUUID:       uuidSelf, LeaderUUID: uuidLeader,
	})
	if r.Diverge != "" {
		t.Fatalf("不该判为不一致: %s", r.Diverge)
	}
	if r.IOFatal || r.SQLFatal {
		t.Fatalf("线程在跑，不该判致命")
	}
}

// errant transaction：本机有主库没有的事务 → 必须拦。
func TestConsistencyDetectsNotSubset(t *testing.T) {
	r := CheckConsistency(ConsistencyInput{
		ReplIO: true, ReplSQL: true,
		SelfExecuted:   uuidLeader + ":1-587," + uuidSelf + ":1-15",
		LeaderExecuted: uuidLeader + ":1-587," + uuidSelf + ":1-10",
		SelfUUID:       uuidSelf, LeaderUUID: uuidLeader,
	})
	if !strings.HasPrefix(r.Diverge, "gtid_not_subset") {
		t.Fatalf("应报子集缺失，实际 %q", r.Diverge)
	}
}

// 第三个 uuid = 有人绕过复制写过副本，优先级高于子集判断。
func TestConsistencyDetectsErrantUUID(t *testing.T) {
	r := CheckConsistency(ConsistencyInput{
		ReplIO: true, ReplSQL: true,
		SelfExecuted:   uuidLeader + ":1-10," + uuidAlien + ":1-2",
		LeaderExecuted: uuidLeader + ":1-587",
		SelfUUID:       uuidSelf, LeaderUUID: uuidLeader,
	})
	if r.Diverge != "errant_uuid:"+uuidAlien {
		t.Fatalf("应报 errant uuid，实际 %q", r.Diverge)
	}
	if len(r.ErrantUUIDs) != 1 {
		t.Fatalf("应只报一个 errant uuid，实际 %v", r.ErrantUUIDs)
	}
}

// 历史遗留 uuid（旧主快照带进来的）两边都有，不能当成 errant 误杀——线上踩过。
func TestConsistencySharedLegacyUUIDIsClean(t *testing.T) {
	r := CheckConsistency(ConsistencyInput{
		ReplIO: true, ReplSQL: true,
		SelfExecuted:   uuidAlien + ":1-587," + uuidLeader + ":1-7578",
		LeaderExecuted: uuidAlien + ":1-587," + uuidLeader + ":1-7579",
		SelfUUID:       uuidAlien, LeaderUUID: uuidLeader,
	})
	if r.Diverge != "" {
		t.Fatalf("两边共有的历史 uuid 不该判 errant: %s", r.Diverge)
	}
}

// 线程停 + Last_Error 非空 = 致命；线程在跑 + 历史错误文本 = 放行（最常见的误杀点）。
func TestConsistencyErrorOnlyWhenThreadDown(t *testing.T) {
	in := ConsistencyInput{ReplIO: true, ReplSQL: true, SQLError: "Error 1032 ..."}
	if r := CheckConsistency(in); r.SQLFatal || r.IOFatal {
		t.Fatalf("线程在跑时不应因历史错误文本判死")
	}
	in.ReplSQL = false
	if r := CheckConsistency(in); !r.SQLFatal {
		t.Fatalf("SQL 线程停住且有错误文本，应判致命")
	}
}

// leader 账本未知（对端不可达 / leader 未选出）时跳过 GTID 校验，不能误杀。
func TestConsistencySkipsWhenLeaderUnknown(t *testing.T) {
	r := CheckConsistency(ConsistencyInput{
		ReplIO: true, ReplSQL: true,
		SelfExecuted: uuidSelf + ":1-15", LeaderExecuted: "",
		SelfUUID: uuidSelf, LeaderUUID: uuidLeader,
	})
	if r.Diverge != "" {
		t.Fatalf("leader 未知时不该判不一致: %s", r.Diverge)
	}
}

// gap = 已收未执行的积压量，只观测不改判决。
func TestConsistencyGapIsObservational(t *testing.T) {
	r := CheckConsistency(ConsistencyInput{
		ReplIO: true, ReplSQL: true,
		SelfExecuted:   uuidLeader + ":1-100",
		LeaderExecuted: uuidLeader + ":1-200",
		RetrievedGtid:  uuidLeader + ":1-150",
		SelfUUID:       uuidSelf, LeaderUUID: uuidLeader,
	})
	if r.GapTx != 50 {
		t.Fatalf("积压量应为 50，实际 %d", r.GapTx)
	}
	if r.Diverge != "" {
		t.Fatalf("积压本身不该判不一致")
	}
}
