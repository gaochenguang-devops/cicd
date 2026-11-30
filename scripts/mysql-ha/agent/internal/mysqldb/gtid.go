package mysqldb

import (
	"context"
	"database/sql"
	"fmt"
	"sort"
	"strconv"
	"strings"
)

// GTIDExecuted 读取 @@global.gtid_executed。
func GTIDExecuted(ctx context.Context, db *sql.DB) (string, error) {
	m, err := QueryOne(ctx, db, "SELECT @@global.gtid_executed AS g")
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(m["g"]), nil
}

type interval struct{ lo, hi int64 }

// GTIDSubset 判断 a 是否被 b 完全覆盖（a ⊆ b）。
// 用于旧主回归前的一致性校验：本机执行过的事务必须都存在于新主，
// 否则说明存在 errant transaction，不能直接挂回集群。
func GTIDSubset(a, b string) (bool, string) {
	as := parseGTID(a)
	bs := parseGTID(b)
	for uuid, ivs := range as {
		bivs := bs[uuid]
		if len(bivs) == 0 {
			return false, fmt.Sprintf("本机 uuid=%s 的事务对端完全没有", uuid)
		}
		merged := mergeIntervals(bivs)
		for _, iv := range ivs {
			if !covered(iv, merged) {
				return false, fmt.Sprintf("uuid=%s 事务 %d-%d 不在对端 gtid_executed 中", uuid, iv.lo, iv.hi)
			}
		}
	}
	return true, ""
}

func parseGTID(s string) map[string][]interval {
	out := map[string][]interval{}
	s = strings.TrimSpace(s)
	if s == "" {
		return out
	}
	for _, part := range strings.Split(s, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		segs := strings.Split(part, ":")
		if len(segs) < 2 {
			continue
		}
		uuid := segs[0]
		for _, r := range segs[1:] {
			lo, hi, ok := parseRange(r)
			if !ok {
				continue
			}
			out[uuid] = append(out[uuid], interval{lo, hi})
		}
	}
	return out
}

func parseRange(s string) (int64, int64, bool) {
	if i := strings.Index(s, "-"); i >= 0 {
		lo, err1 := strconv.ParseInt(strings.TrimSpace(s[:i]), 10, 64)
		hi, err2 := strconv.ParseInt(strings.TrimSpace(s[i+1:]), 10, 64)
		if err1 != nil || err2 != nil || lo > hi {
			return 0, 0, false
		}
		return lo, hi, true
	}
	v, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
	if err != nil {
		return 0, 0, false
	}
	return v, v, true
}

func mergeIntervals(ivs []interval) []interval {
	sort.Slice(ivs, func(i, j int) bool {
		if ivs[i].lo == ivs[j].lo {
			return ivs[i].hi < ivs[j].hi
		}
		return ivs[i].lo < ivs[j].lo
	})
	out := make([]interval, 0, len(ivs))
	for _, iv := range ivs {
		if n := len(out); n > 0 && iv.lo <= out[n-1].hi+1 {
			if iv.hi > out[n-1].hi {
				out[n-1].hi = iv.hi
			}
			continue
		}
		out = append(out, iv)
	}
	return out
}

func covered(iv interval, merged []interval) bool {
	for _, m := range merged {
		if m.lo <= iv.lo && m.hi >= iv.hi {
			return true
		}
	}
	return false
}

// GTIDUUIDs 统计每个 server_uuid 名下的事务总数。
// 用于检测 errant transaction：正常集群里集合只应包含"本机 uuid + 主库 uuid"，
// 出现第三个 uuid 说明有人手工在副本上写过（或历史遗留的脏事务）。
func GTIDUUIDs(s string) map[string]int64 {
	out := map[string]int64{}
	for uuid, ivs := range parseGTID(s) {
		var n int64
		for _, iv := range mergeIntervals(ivs) {
			n += iv.hi - iv.lo + 1
		}
		out[uuid] = n
	}
	return out
}

// GTIDGapCount 统计 a 中有、但 b 中没有覆盖的事务条数。
// 副本侧用它衡量 "Retrieved_Gtid_Set 超前 Executed_Gtid_Set" 的积压量：
// 已收到但还没执行的事务数，持续 >0 说明 SQL 线程在落后。
func GTIDGapCount(a, b string) int64 {
	as := parseGTID(a)
	bs := parseGTID(b)
	var gap int64
	for uuid, ivs := range as {
		merged := mergeIntervals(bs[uuid])
		for _, iv := range ivs {
			gap += iv.hi - iv.lo + 1 - coveredCount(iv, merged)
		}
	}
	return gap
}

// coveredCount 返回 iv 中被 merged 覆盖的事务条数。
func coveredCount(iv interval, merged []interval) int64 {
	var n int64
	for _, m := range merged {
		lo, hi := iv.lo, iv.hi
		if m.lo > lo {
			lo = m.lo
		}
		if m.hi < hi {
			hi = m.hi
		}
		if hi >= lo {
			n += hi - lo + 1
		}
	}
	return n
}

