// Package election 封装 etcd 选举：一个会话同时承担"竞选"和"观察 leader"（P1-8）。
//
// 观察者不再单独开 session/lease：election 的 leader key 结构是
// <prefix>/<leaseID>，直接按 create_revision 升序取第一条即可，语义与
// concurrency.Election.Leader() 一致，但省掉一个 lease 和一份"第二真相"。
package election

import (
	"context"
	"log/slog"
	"sync/atomic"
	"time"

	clientv3 "go.etcd.io/etcd/client/v3"
	"go.etcd.io/etcd/client/v3/concurrency"
)

// Campaigner 驱动选主循环。
type Campaigner struct {
	Cli             *clientv3.Client
	Prefix          string
	Node            string
	TTL             int64
	Log             *slog.Logger
	NoCampaignUntil *atomic.Int64 // 冷静期（本机主动让位后暂不竞选）

	OnLeader    func(self bool)
	OnLeaseLost func(reason string)

	ResignCh     <-chan struct{}
	ResignReason func() string

	LeaseRemainSec *atomic.Int64
}

// Run 阻塞运行选主循环，ctx 取消后退出。
func (c *Campaigner) Run(ctx context.Context) {
	for ctx.Err() == nil {
		// 冷静期：本机刚让位，不要立刻抢回领导权
		if until := c.NoCampaignUntil.Load(); until > 0 && time.Now().UnixNano() < until {
			time.Sleep(500 * time.Millisecond)
			continue
		}

		sess, err := concurrency.NewSession(c.Cli, concurrency.WithTTL(int(c.TTL)), concurrency.WithContext(ctx))
		if err != nil {
			c.Log.Error("etcd 会话建立失败", "err", err)
			c.OnLeader(false)
			sleepCtx(ctx, 2*time.Second)
			continue
		}
		done := sess.Done()
		el := concurrency.NewElection(sess, c.Prefix)
		if err := el.Campaign(ctx, c.Node); err != nil {
			if ctx.Err() != nil {
				_ = sess.Close()
				return
			}
			c.Log.Warn("竞选失败", "err", err)
			c.OnLeader(false)
			_ = sess.Close()
			sleepCtx(ctx, 2*time.Second)
			continue
		}

		c.OnLeader(true)
		c.Log.Info("获得领导权", "ttl_sec", c.TTL, "epoch_hint", time.Now().UnixNano())

		// 租约余量监控：5s 一次 TimeToLive，写入 gauge
		ttlStop := make(chan struct{})
		go c.watchLeaseTTL(ctx, int64(sess.Lease()), ttlStop)

		select {
		case <-c.ResignCh:
			reason := "unknown"
			if c.ResignReason != nil {
				reason = c.ResignReason()
			}
			c.Log.Info("主动让位", "reason", reason)
			c.OnLeader(false)
			rctx, cancel := context.WithTimeout(ctx, 2*time.Second)
			_ = el.Resign(rctx)
			cancel()
			_ = sess.Close()
		case <-done:
			close(ttlStop)
			c.Log.Warn("etcd 租约丢失，自降级", "reason", "lease_lost")
			c.OnLeader(false)
			_ = sess.Close()
			if c.OnLeaseLost != nil {
				c.OnLeaseLost("lease_lost")
			}
			return
		case <-ctx.Done():
			close(ttlStop)
			c.OnLeader(false)
			_ = sess.Close()
			return
		}
		close(ttlStop)
	}
}

func (c *Campaigner) watchLeaseTTL(ctx context.Context, leaseID int64, stop <-chan struct{}) {
	tk := time.NewTicker(5 * time.Second)
	defer tk.Stop()
	for {
		select {
		case <-stop:
			c.LeaseRemainSec.Store(0)
			return
		case <-ctx.Done():
			c.LeaseRemainSec.Store(0)
			return
		case <-tk.C:
			rctx, cancel := context.WithTimeout(ctx, 2*time.Second)
			resp, err := c.Cli.TimeToLive(rctx, clientv3.LeaseID(leaseID))
			cancel()
			if err == nil {
				c.LeaseRemainSec.Store(resp.TTL)
			} else {
				c.LeaseRemainSec.Store(0)
			}
		}
	}
}

// Leader 直接读 election key 的第一个（create_revision 最小即最早入队者）。
func (c *Campaigner) Leader(ctx context.Context) string {
	rctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	resp, err := c.Cli.Get(rctx, c.Prefix+"/",
		clientv3.WithPrefix(),
		clientv3.WithSort(clientv3.SortByCreateRevision, clientv3.SortAscend),
		clientv3.WithLimit(1),
	)
	if err != nil || len(resp.Kvs) == 0 {
		return ""
	}
	return string(resp.Kvs[0].Value)
}

func sleepCtx(ctx context.Context, d time.Duration) {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
	case <-t.C:
	}
}
