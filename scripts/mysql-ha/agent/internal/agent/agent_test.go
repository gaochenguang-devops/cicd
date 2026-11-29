package agent

import (
	"context"
	"database/sql"
	"io"
	"log/slog"
	"testing"
	"time"

	"mysql-ha-agent/internal/config"
	"mysql-ha-agent/internal/metrics"
	"mysql-ha-agent/internal/mysqldb"
)

type stubFencer struct{ err error }

func (s stubFencer) Name() string                    { return "stub" }
func (s stubFencer) Fence(context.Context) error      { return s.err }

func newTestAgent() *Agent {
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	return &Agent{
		Cfg:      config.Config{PromoteMargin: 5 * time.Second},
		Log:      log,
		Met:      &metrics.Metrics{},
		fencer:   stubFencer{},
		resignCh: make(chan struct{}, 1),
	}
}

func dummyDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("mysql", "u:p@tcp(127.0.0.1:1)/x")
	if err != nil {
		t.Fatalf("sql.Open: %v", err)
	}
	return db
}

func TestPeerIsolatedNoPeerDSN(t *testing.T) {
	a := newTestAgent()
	ok, _, err := a.peerIsolated(context.Background(), mysqldb.Probe{}, time.Now())
	if !ok || err != nil {
		t.Fatalf("无对端时应直接放行, ok=%v err=%v", ok, err)
	}
}

// P0-1 回归用例：对端刚不可达时绝不放行，即使本机已经当 leader 很久。
func TestPeerIsolatedUnreachableShortWindow(t *testing.T) {
	a := newTestAgent()
	a.Peer = dummyDB(t)
	a.peerDownSince = time.Now() // 刚开始不可达
	ok, why, err := a.peerIsolated(context.Background(), mysqldb.Probe{}, time.Now())
	if ok || err != nil {
		t.Fatalf("连续不可达不足 margin 时不应放行, ok=%v why=%s err=%v", ok, why, err)
	}
}

func TestPeerIsolatedUnreachableLongEnough(t *testing.T) {
	a := newTestAgent()
	a.Peer = dummyDB(t)
	a.peerDownSince = time.Now().Add(-10 * time.Second)
	ok, why, err := a.peerIsolated(context.Background(), mysqldb.Probe{}, time.Now())
	if !ok || err != nil {
		t.Fatalf("连续不可达超过 margin 应放行, ok=%v why=%s err=%v", ok, why, err)
	}
	if why == "" {
		t.Fatalf("应给出放行原因")
	}
}

func TestPeerIsolatedWritableFenceFails(t *testing.T) {
	a := newTestAgent()
	a.Peer = dummyDB(t)
	a.fencer = stubFencer{err: context.DeadlineExceeded}
	ok, why, err := a.peerIsolated(context.Background(), mysqldb.Probe{OK: true, RO: false}, time.Now())
	if ok || err == nil {
		t.Fatalf("围栏失败必须返回错误, ok=%v why=%s err=%v", ok, why, err)
	}
}

func TestPeerIsolatedWritableButAlreadyReadOnly(t *testing.T) {
	a := newTestAgent()
	a.Peer = dummyDB(t)
	ok, why, err := a.peerIsolated(context.Background(), mysqldb.Probe{OK: true, RO: true}, time.Now())
	if !ok || err != nil {
		t.Fatalf("对端已只读应放行, ok=%v why=%s err=%v", ok, why, err)
	}
}

func TestResignIdempotent(t *testing.T) {
	a := newTestAgent()
	a.Cfg.SelfDownGrace = 15 * time.Second
	a.leaderSelf.Store(true)
	a.Resign("test")
	if a.leaderSelf.Load() {
		t.Fatalf("resign 后 leaderSelf 应为 false")
	}
	select {
	case <-a.ResignCh():
	default:
		t.Fatalf("应发送一趟让位信号")
	}
	// 第二次不应再有信号
	a.Resign("test2")
	select {
	case <-a.ResignCh():
		t.Fatalf("重复 resign 不应再发信号")
	default:
	}
	if a.NoCampaignUntil().Load() <= time.Now().UnixNano() {
		t.Fatalf("应设置冷静期")
	}
}
