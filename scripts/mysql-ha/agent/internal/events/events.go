// Package events 把关键事件归档到 etcd，供事后复盘 RTO 与原因（P1-9）。
//
// 键：/mysql-ha/events/<unixnano>-<node>-<kind>
// 值：JSON；每个事件带独立 lease，到期自动清理，不需要额外的 GC 逻辑。
package events

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"time"

	clientv3 "go.etcd.io/etcd/client/v3"

	"mysql-ha-agent/internal/metrics"
)

// Recorder 写入事件归档。
type Recorder struct {
	Cli    *clientv3.Client
	Prefix string
	Node   string
	TTL    time.Duration
	Met    *metrics.Metrics
	Log    *slog.Logger
}

// Emit 写一条事件。失败只记日志，绝不影响主流程。
func (r *Recorder) Emit(ctx context.Context, kind string, fields map[string]any) {
	if r == nil || r.Cli == nil {
		return
	}
	if r.Met != nil {
		r.Met.EventsTotal.Add(1)
	}
	body := map[string]any{
		"node": r.Node,
		"kind": kind,
		"at":   time.Now().Format(time.RFC3339Nano),
	}
	for k, v := range fields {
		body[k] = v
	}
	val, err := json.Marshal(body)
	if err != nil {
		return
	}

	lease, err := r.Cli.Grant(ctx, int64(r.TTL.Seconds()))
	if err != nil {
		if r.Log != nil {
			r.Log.Warn("事件归档 Grant 失败", "err", err)
		}
		return
	}
	key := fmt.Sprintf("%s/%d-%s-%s", r.Prefix, time.Now().UnixNano(), r.Node, kind)
	putCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	if _, err := r.Cli.Put(putCtx, key, string(val), clientv3.WithLease(lease.ID)); err != nil {
		if r.Log != nil {
			r.Log.Warn("事件归档 Put 失败", "err", err)
		}
	}
}
