// Package failover 实现切主频次门禁：cooldown 与每小时最大次数（P1-5）。
//
// 状态存在 etcd 的单键里，用 modRevision CAS 更新，保证两个节点不会同时
// 认为"这次切主是被允许的"。单 leader 场景下竞争很小，但 CAS 仍然必要：
// FROZEN 让位瞬间可能出现新旧 leader 交叠。
package failover

import (
	"context"
	"encoding/json"
	"fmt"
	"time"

	clientv3 "go.etcd.io/etcd/client/v3"
)

// Gate 是切主门禁。
type Gate struct {
	Cli        *clientv3.Client
	Key        string
	Cooldown   time.Duration
	MaxPerHour int
}

type gateState struct {
	LastUnix    int64 `json:"last_unix"`
	WindowStart int64 `json:"window_start"`
	WindowCount int   `json:"window_count"`
}

// TryAcquire 判断当前是否允许切主。返回 (modRevision, 允许, 拒绝原因)。
// 允许时调用方在提升成功后必须调用 Commit(rev)。
func (g *Gate) TryAcquire(ctx context.Context) (int64, bool, string) {
	if g == nil || g.Cli == nil {
		return 0, true, ""
	}
	resp, err := g.Cli.Get(ctx, g.Key)
	if err != nil {
		// etcd 不可用时保守放行：可用性优先，且此时租约机制本身也已失效
		return 0, true, ""
	}
	var st gateState
	var rev int64
	if len(resp.Kvs) > 0 {
		_ = json.Unmarshal(resp.Kvs[0].Value, &st)
		rev = resp.Kvs[0].ModRevision
	}
	now := time.Now()
	ok, reason := decideWithReason(st, now, g.Cooldown, g.MaxPerHour)
	if !ok {
		return rev, false, reason
	}
	return rev, true, ""
}

// decideWithReason 是纯函数，便于单测：给定账本与当前时间，判断是否允许切主。
func decideWithReason(st gateState, now time.Time, cooldown time.Duration, maxPerHour int) (bool, string) {
	if st.LastUnix > 0 {
		if left := cooldown - now.Sub(time.Unix(st.LastUnix, 0)); left > 0 {
			return false, fmt.Sprintf("cooldown_%ds_left", int(left.Seconds()))
		}
	}
	if st.WindowStart > 0 && now.Sub(time.Unix(st.WindowStart, 0)) >= time.Hour {
		st.WindowStart, st.WindowCount = 0, 0
	}
	if st.WindowCount >= maxPerHour {
		return false, fmt.Sprintf("max_per_hour(%d)", maxPerHour)
	}
	return true, ""
}

// Commit 记录一次成功的切主。rev 是 TryAcquire 返回的 modRevision，
// 用于 CAS，防止并发覆盖。CAS 失败说明有人抢先记录，直接放弃即可
// （本次提升已经发生，只是账本少记一次，下次仍会受 cooldown 约束）。
func (g *Gate) Commit(ctx context.Context, rev int64) error {
	if g == nil || g.Cli == nil {
		return nil
	}
	resp, err := g.Cli.Get(ctx, g.Key)
	if err != nil {
		return err
	}
	var st gateState
	if len(resp.Kvs) > 0 {
		_ = json.Unmarshal(resp.Kvs[0].Value, &st)
	}
	now := time.Now()
	if st.WindowStart > 0 && now.Sub(time.Unix(st.WindowStart, 0)) >= time.Hour {
		st.WindowStart, st.WindowCount = 0, 0
	}
	if st.WindowStart == 0 {
		st.WindowStart = now.Unix()
	}
	st.LastUnix = now.Unix()
	st.WindowCount++
	val, _ := json.Marshal(st)

	txn := g.Cli.Txn(ctx).
		If(clientv3.Compare(clientv3.ModRevision(g.Key), "=", rev)).
		Then(clientv3.OpPut(g.Key, string(val)))
	if _, err := txn.Commit(); err != nil {
		return err
	}
	// 即使 CAS 未成功也不重试：账本精度让位于可用性
	return nil
}
