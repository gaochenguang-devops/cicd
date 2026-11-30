// Package config 负责 ha-agent 的配置装配与合法性校验。
//
// 环境变量一律用"整数秒"，内部统一转成 time.Duration，避免调用点到处写
// time.Duration(x)*time.Second。
package config

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"time"
)

// 围栏模式。
//
// 设计边界：Agent 的职责是"保证本机 MySQL"，不通过 SSH / 外部命令去动对端进程。
// 因此只保留两种模式：
//   - sql  ：连到对端 mysqld 执行 SET read_only=1（纯 SQL，不碰进程）
//   - none ：不做围栏，仅调试用
const (
	FenceSQL  = "sql"
	FenceNone = "none"
)

// Config 是 ha-agent 全部运行参数。
type Config struct {
	Node     string
	Peer     string
	Etcd     []string
	Listen   string
	MyDSN    string
	PeerDSN  string
	ReplUser string
	ReplPass string

	// 时间与阈值
	LeaseTTL          time.Duration // etcd 租约 TTL，决定故障检测上限
	PromoteMargin     time.Duration // 对端连续不可达多久才允许"无围栏提升"
	WriteProbe        time.Duration // 写探针间隔
	SnapshotMaxAge    time.Duration // 快照最大年龄，超过则 /healthz 和 /health/* 一律拒绝
	WriteProbeMaxAge  time.Duration // 写探针结果最大年龄
	SelfDownGrace     time.Duration // 本机自我让位后，禁止重新竞选的冷静期
	SelfDownThreshold int           // 连续探测失败几次判定"本机 mysqld 已死"
	WriteProbeFailLimit int         // 连续写探针失败几次判定"本机写不可用"，必须让位
	PromoteRetryEvery   time.Duration // 提升失败后的重试退避
	PromoteFailLimit    int           // 提升连续失败几次后放弃本次领导权
	Cooldown          time.Duration // 两次切主的最小间隔
	MaxPerHour        int           // 每小时最多切主次数
	EventTTL          time.Duration // 事件归档保留时长

	FenceMode  string
	AdminToken string
	Version    string
}

// Load 从环境变量装配配置，不做校验（校验交给 Validate）。
func Load() Config {
	sec := func(k string, def int) time.Duration {
		v, err := strconv.Atoi(env(k, strconv.Itoa(def)))
		if err != nil || v <= 0 {
			v = def
		}
		return time.Duration(v) * time.Second
	}
	dur := func(k string, def time.Duration) time.Duration {
		v := env(k, "")
		if v == "" {
			return def
		}
		d, err := time.ParseDuration(v)
		if err != nil || d <= 0 {
			return def
		}
		return d
	}
	dsn := func(addr string) string {
		if addr == "" {
			return ""
		}
		return fmt.Sprintf("%s:%s@tcp(%s)/ha_meta?timeout=1s&readTimeout=2s&parseTime=true&interpolateParams=true",
			env("MYSQL_USER", "haagent"), os.Getenv("MYSQL_PASS"), addr)
	}

	myDSN := env("MYSQL_DSN", "")
	if myDSN == "" {
		myDSN = dsn(env("MYSQL_ADDR", "127.0.0.1:3306"))
	}
	peerDSN := env("PEER_DSN", "")
	if peerDSN == "" {
		peerDSN = dsn(env("PEER_ADDR", ""))
	}

	return Config{
		Node:     env("NODE_NAME", "n1"),
		Peer:     env("PEER_NAME", "n2"),
		Etcd:     splitList(env("ETCD_ENDPOINTS", "etcd-client:2379")),
		Listen:   env("LISTEN", "0.0.0.0:8080"),
		MyDSN:    myDSN,
		PeerDSN:  peerDSN,
		ReplUser: env("REPL_USER", "repl"),
		ReplPass: os.Getenv("REPL_PASS"),

		LeaseTTL:          sec("LEASE_TTL", 10),
		PromoteMargin:     sec("PROMOTE_MARGIN", 5),
		WriteProbe:        sec("WRITE_PROBE_SEC", 5),
		SnapshotMaxAge:    dur("SNAPSHOT_MAX_AGE", 5*time.Second),
		WriteProbeMaxAge:  dur("WRITE_PROBE_MAX_AGE", 10*time.Second),
		SelfDownGrace:     sec("SELF_DOWN_GRACE", 15),
		SelfDownThreshold: atoi(env("SELF_DOWN_THRESHOLD", "3"), 3),
		WriteProbeFailLimit: atoi(env("WRITE_PROBE_FAIL_LIMIT", "3"), 3),
		PromoteRetryEvery:   sec("PROMOTE_RETRY_SEC", 5),
		PromoteFailLimit:    atoi(env("PROMOTE_FAIL_LIMIT", "3"), 3),
		Cooldown:          sec("FAILOVER_COOLDOWN", 300),
		MaxPerHour:        atoi(env("FAILOVER_MAX_PER_HOUR", "2"), 2),
		EventTTL:          time.Duration(atoi(env("EVENT_TTL_HOURS", "2160"), 2160)) * time.Hour, // 默认 90 天

		FenceMode:  env("FENCE_MODE", FenceSQL),
		AdminToken: os.Getenv("ADMIN_TOKEN"),
		Version:    env("AGENT_VERSION", "dev"),
	}
}

// Validate 在启动时做参数校验：宁可起不来，也不要带着错参数跑（P2-14）。
func (c Config) Validate() error {
	var errs []string
	add := func(f string, args ...any) { errs = append(errs, fmt.Sprintf(f, args...)) }

	if c.Node == "" {
		add("NODE_NAME 不能为空")
	}
	if c.Peer == "" {
		add("PEER_NAME 不能为空")
	}
	if c.Peer != "" && c.Peer == c.Node {
		add("NODE_NAME(%s) 与 PEER_NAME 不能相同", c.Node)
	}
	if len(c.Etcd) == 0 {
		add("ETCD_ENDPOINTS 不能为空")
	}
	if c.MyDSN == "" {
		add("MYSQL_ADDR/MYSQL_DSN 不能为空")
	}
	if c.LeaseTTL < 5*time.Second {
		add("LEASE_TTL=%s 过小：<5s 会造成租约抖动，建议 10s", c.LeaseTTL)
	}
	if c.PromoteMargin < time.Second {
		add("PROMOTE_MARGIN=%s 过小：<1s 会在对端一次网络抖动时就放行围栏", c.PromoteMargin)
	}
	if c.PromoteMargin >= c.LeaseTTL {
		add("PROMOTE_MARGIN=%s >= LEASE_TTL=%s：对端永远等不到租约过期，切主不可能成功", c.PromoteMargin, c.LeaseTTL)
	}
	if c.WriteProbe < time.Second || c.WriteProbe > 30*time.Second {
		add("WRITE_PROBE_SEC=%s 越界：应在 1s~30s", c.WriteProbe)
	}
	if c.WriteProbeMaxAge <= c.WriteProbe {
		add("WRITE_PROBE_MAX_AGE=%s 必须大于 WRITE_PROBE_SEC=%s", c.WriteProbeMaxAge, c.WriteProbe)
	}
	if c.SnapshotMaxAge < time.Second {
		add("SNAPSHOT_MAX_AGE=%s 过小：tick 周期为 1s，至少 2s", c.SnapshotMaxAge)
	}
	if c.SelfDownThreshold < 2 {
		add("SELF_DOWN_THRESHOLD=%d 过小：至少 2 次连续失败才判定本机 mysqld 死亡", c.SelfDownThreshold)
	}
	if c.WriteProbeFailLimit < 1 {
		add("WRITE_PROBE_FAIL_LIMIT=%d 必须 >=1", c.WriteProbeFailLimit)
	}
	if c.PromoteRetryEvery < time.Second || c.PromoteRetryEvery > 30*time.Second {
		add("PROMOTE_RETRY_SEC=%s 越界：应在 1s~30s", c.PromoteRetryEvery)
	}
	if c.PromoteFailLimit < 1 {
		add("PROMOTE_FAIL_LIMIT=%d 必须 >=1", c.PromoteFailLimit)
	}
	if c.MaxPerHour < 1 {
		add("FAILOVER_MAX_PER_HOUR=%d 必须 >=1", c.MaxPerHour)
	}
	switch c.FenceMode {
	case FenceSQL, FenceNone:
	default:
		add("FENCE_MODE=%q 非法：只支持 sql|none（Agent 不提供通过 SSH/命令停对端进程的能力）", c.FenceMode)
	}
	if c.AdminToken == "" && c.FenceMode == FenceSQL {
		add("ADMIN_TOKEN 为空：/admin/unfreeze 将不可用（可用但请显式设置）")
	}
	if len(errs) > 0 {
		return fmt.Errorf("配置校验失败:\n  - %s", strings.Join(errs, "\n  - "))
	}
	return nil
}

func env(k, d string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return d
}

func atoi(s string, def int) int {
	v, err := strconv.Atoi(s)
	if err != nil {
		return def
	}
	return v
}

func splitList(s string) []string {
	parts := strings.Split(s, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		if t := strings.TrimSpace(p); t != "" {
			out = append(out, t)
		}
	}
	return out
}
