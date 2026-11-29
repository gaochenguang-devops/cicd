package config

import (
	"testing"
	"time"
)

func valid() Config {
	return Config{
		Node: "mysql-a", Peer: "mysql-b",
		Etcd: []string{"http://etcd-0:2379"}, Listen: ":8080",
		MyDSN: "u:p@tcp(127.0.0.1:3306)/ha_meta",
		PeerDSN: "u:p@tcp(mysql-b:3306)/ha_meta",
		LeaseTTL: 10 * time.Second, PromoteMargin: 5 * time.Second,
		WriteProbe: 5 * time.Second, WriteProbeMaxAge: 10 * time.Second,
		SnapshotMaxAge: 5 * time.Second, SelfDownGrace: 15 * time.Second,
		SelfDownThreshold: 3, MaxPerHour: 2, Cooldown: 300 * time.Second,
		FenceMode: FenceSQL, AdminToken: "t",
	}
}

func TestValidateOK(t *testing.T) {
	if err := valid().Validate(); err != nil {
		t.Fatalf("合法配置被拒: %v", err)
	}
}

func TestValidateRejects(t *testing.T) {
	cases := []struct {
		name string
		mod  func(*Config)
	}{
		{"TTL 过小", func(c *Config) { c.LeaseTTL = 2 * time.Second }},
		{"margin 过大", func(c *Config) { c.PromoteMargin = 12 * time.Second }},
		{"margin 过小", func(c *Config) { c.PromoteMargin = 0 }},
		{"node 与 peer 相同", func(c *Config) { c.Peer = c.Node }},
		{"fence 模式非法", func(c *Config) { c.FenceMode = "ssh" }},
		{"exec 无占位符", func(c *Config) { c.FenceMode = FenceExec; c.FenceCmd = "systemctl stop mysqld" }},
		{"阈值过小", func(c *Config) { c.SelfDownThreshold = 1 }},
		{"write probe 越界", func(c *Config) { c.WriteProbe = 60 * time.Second }},
		{"无 DSN", func(c *Config) { c.MyDSN = "" }},
	}
	for _, tc := range cases {
		c := valid()
		tc.mod(&c)
		if err := c.Validate(); err == nil {
			t.Errorf("%s: 期望校验失败，实际通过", tc.name)
		}
	}
}
