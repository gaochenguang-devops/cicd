// ha-agent 入口：装配依赖、启动 HTTP 与选举循环、跑 1s tick。
package main

import (
	"context"
	"errors"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	clientv3 "go.etcd.io/etcd/client/v3"

	"mysql-ha-agent/internal/agent"
	"mysql-ha-agent/internal/config"
	"mysql-ha-agent/internal/election"
	"mysql-ha-agent/internal/events"
	"mysql-ha-agent/internal/failover"
	"mysql-ha-agent/internal/httpapi"
	"mysql-ha-agent/internal/logging"
	"mysql-ha-agent/internal/metrics"
	"mysql-ha-agent/internal/mysqldb"
)

func main() {
	cfg := config.Load()
	log := logging.New(env("LOG_LEVEL", "info"), cfg.Node)

	if err := cfg.Validate(); err != nil {
		log.Error("配置非法，拒绝启动", "err", err)
		os.Exit(78) // EX_CONFIG
	}
	log.Info("ha-agent 启动",
		"version", cfg.Version,
		"peer", cfg.Peer,
		"etcd", cfg.Etcd,
		"listen", cfg.Listen,
		"fence_mode", cfg.FenceMode,
		"lease_ttl", cfg.LeaseTTL.String(),
		"promote_margin", cfg.PromoteMargin.String(),
		"cooldown", cfg.Cooldown.String(),
		"max_per_hour", cfg.MaxPerHour,
	)

	self := mysqldb.Open(cfg.MyDSN, log)
	if self == nil {
		log.Error("无法建立本机 MySQL 连接池", "dsn", "MYSQL_ADDR")
		os.Exit(1)
	}
	peer := mysqldb.Open(cfg.PeerDSN, log)

	cli, err := clientv3.New(clientv3.Config{Endpoints: cfg.Etcd, DialTimeout: 2 * time.Second})
	if err != nil {
		log.Error("etcd 客户端创建失败", "err", err)
		os.Exit(1)
	}
	defer func() { _ = cli.Close() }()

	met := &metrics.Metrics{}
	gate := &failover.Gate{
		Cli:        cli,
		Key:        "/mysql-ha/failover/state",
		Cooldown:   cfg.Cooldown,
		MaxPerHour: cfg.MaxPerHour,
	}
	rec := &events.Recorder{
		Cli:    cli,
		Prefix: "/mysql-ha/events",
		Node:   cfg.Node,
		TTL:    cfg.EventTTL,
		Met:    met,
		Log:    log,
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	var camp *election.Campaigner
	// 每轮通过 Campaigner.Leader 读取真实 leader，避免"第二份真相"
	a := agent.New(cfg, log, self, peer, gate, rec, met, func(c context.Context) string {
		if camp == nil {
			return ""
		}
		return camp.Leader(c)
	})

	camp = &election.Campaigner{
		Cli:             cli,
		Prefix:          "/mysql-ha/election/leader",
		Node:            cfg.Node,
		TTL:             int64(cfg.LeaseTTL.Seconds()),
		Log:             log,
		NoCampaignUntil: a.NoCampaignUntil(),
		OnLeader:        a.SetLeader,
		OnLeaseLost: func(reason string) {
			a.HandleLeaseLost(context.Background())
			log.Error("退出进程以触发容器重启", "reason", reason)
			os.Exit(2)
		},
		ResignCh:       a.ResignCh(),
		ResignReason:   a.ResignReason,
		LeaseRemainSec: &met.LeaseRemainSec,
	}
	go camp.Run(ctx)

	srv := &http.Server{
		Addr:              cfg.Listen,
		Handler:           httpapi.New(a, cfg, met).Handler(),
		ReadHeaderTimeout: 2 * time.Second,
	}
	go func() {
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Error("HTTP 服务退出", "err", err)
			os.Exit(1)
		}
	}()

	// 信号处理：SIGTERM 优雅退出
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		s := <-sig
		log.Info("收到信号，退出", "signal", s.String())
		cancel()
		sctx, scancel := context.WithTimeout(context.Background(), 5*time.Second)
		_ = srv.Shutdown(sctx)
		scancel()
	}()

	a.Run(ctx)

	// 退出前把本机置为只读，避免进程没了却仍可写
	_ = mysqldb.SetReadOnly(context.Background(), self, true)
	log.Info("ha-agent 已停止")
}

func env(k, d string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return d
}
