// ha-agent: etcd 租约决定"谁可写"，用 /health/rw、/health/ro 把判定结果投影给 HAProxy。
// 设计依据：docs/07-mysql/MySQL双节点高可用方案设计.md（v0.3）。
package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	_ "github.com/go-sql-driver/mysql"
	clientv3 "go.etcd.io/etcd/client/v3"
	"go.etcd.io/etcd/client/v3/concurrency"
)

type Config struct {
	Node          string
	Peer          string
	Etcd          []string
	Listen        string
	MyDSN         string
	PeerDSN       string
	ReplUser      string
	ReplPass      string
	LeaseTTL      int
	PromoteMargin int
	WriteProbe    int
	AdminToken    string
}

type Snapshot struct {
	At             time.Time `json:"-"`
	AtText         string    `json:"at"`
	Node           string    `json:"node"`
	Role           string    `json:"role"`
	State          string    `json:"state"`
	Leader         string    `json:"leader"`
	LeaderIsSelf   bool      `json:"leader_is_self"`
	MySQLProbeOK   bool      `json:"mysql_probe_ok"`
	ReadOnly       bool      `json:"read_only"`
	SuperReadOnly  bool      `json:"super_read_only"`
	ReplIO         bool      `json:"repl_io"`
	ReplSQL        bool      `json:"repl_sql"`
	SourceHost     string    `json:"source_host"`
	LagMs          int64     `json:"lag_ms"`
	PeerOK         bool      `json:"peer_ok"`
	PeerReadOnly   bool      `json:"peer_read_only"`
	PeerReplicaOK  bool      `json:"peer_replica_ok"`
	WriteProbeOKAt string    `json:"write_probe_at"`
	Epoch          int64     `json:"epoch"`
	SemisyncOn     bool      `json:"semisync_on"`
	Frozen         bool      `json:"frozen"`
	Reasons        []string  `json:"reasons,omitempty"`
}

type Agent struct {
	cfg         Config
	db          *sql.DB
	peer        *sql.DB
	snap        atomic.Pointer[Snapshot]
	leaderVal   atomic.Value
	leaderSelf  atomic.Bool
	frozen      atomic.Bool
	epoch       atomic.Int64
	becameAt    atomic.Int64
	writeOKAt   atomic.Int64
	semisyncOn  atomic.Bool
	mu          sync.Mutex
	lastReplTry time.Time
	resignCh    chan struct{}
}

func env(k, d string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return d
}

func loadConfig() Config {
	ttl, _ := strconv.Atoi(env("LEASE_TTL", "10"))
	margin, _ := strconv.Atoi(env("PROMOTE_MARGIN", "5"))
	wp, _ := strconv.Atoi(env("WRITE_PROBE_SEC", "5"))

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
		Node:          env("NODE_NAME", "n1"),
		Peer:          env("PEER_NAME", "n2"),
		Etcd:          strings.Split(env("ETCD_ENDPOINTS", "etcd-client:2379"), ","),
		Listen:        env("LISTEN", "0.0.0.0:8080"),
		MyDSN:         myDSN,
		PeerDSN:       peerDSN,
		ReplUser:      env("REPL_USER", "repl"),
		ReplPass:      env("REPL_PASS", ""),
		LeaseTTL:      ttl,
		PromoteMargin: margin,
		WriteProbe:    wp,
		AdminToken:    env("ADMIN_TOKEN", ""),
	}
}

func openDB(dsn string) *sql.DB {
	if dsn == "" {
		return nil
	}
	db, err := sql.Open("mysql", dsn)
	if err != nil {
		log.Printf("open db: %v", err)
		return nil
	}
	db.SetMaxOpenConns(4)
	db.SetConnMaxLifetime(time.Minute)
	return db
}

func queryOne(db *sql.DB, q string) (map[string]string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	rows, err := db.QueryContext(ctx, q)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	cols, _ := rows.Columns()
	if !rows.Next() {
		return nil, fmt.Errorf("no rows")
	}
	vals := make([]sql.RawBytes, len(cols))
	ptrs := make([]any, len(cols))
	for i := range vals {
		ptrs[i] = &vals[i]
	}
	if err := rows.Scan(ptrs...); err != nil {
		return nil, err
	}
	m := map[string]string{}
	for i, c := range cols {
		m[c] = string(vals[i])
	}
	return m, nil
}

func execSQL(db *sql.DB, stmts ...string) error {
	if db == nil {
		return fmt.Errorf("no db")
	}
	var err error
	// MySQL 重启后连接池里可能残留失效连接，这里做一次重试，避免把瞬时坏连接当成致命错误
	for attempt := 0; attempt < 2; attempt++ {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		err = nil
		for _, s := range stmts {
			if _, e := db.ExecContext(ctx, s); e != nil {
				err = fmt.Errorf("%s: %w", s, e)
				break
			}
		}
		cancel()
		if err == nil {
			return nil
		}
		if !strings.Contains(err.Error(), "invalid connection") && !strings.Contains(err.Error(), "bad connection") {
			return err
		}
		time.Sleep(300 * time.Millisecond)
	}
	return err
}

type probe struct {
	OK      bool
	RO, SRO bool
	ReplIO  bool
	ReplSQL bool
	Source  string
	LagMs   int64
}

func probeMySQL(db *sql.DB, withRepl bool) probe {
	p := probe{}
	if db == nil {
		return p
	}
	m, err := queryOne(db, "SELECT @@global.read_only AS ro, @@global.super_read_only AS sro")
	if err != nil {
		return p
	}
	p.OK = true
	p.RO = m["ro"] == "1"
	p.SRO = m["sro"] == "1"
	if !withRepl {
		return p
	}
	if m2, err := queryOne(db, "SHOW REPLICA STATUS"); err == nil {
		p.Source = m2["Source_Host"]
		p.ReplIO = strings.Contains(m2["Replica_IO_Running"], "Yes")
		p.ReplSQL = strings.Contains(m2["Replica_SQL_Running"], "Yes")
		if v, ok := m2["Seconds_Behind_Source"]; ok && v != "" && v != "NULL" {
			if sec, err := strconv.ParseFloat(v, 64); err == nil {
				p.LagMs = int64(sec * 1000)
			}
		}
	}
	return p
}

func (a *Agent) tick() {
	self := probeMySQL(a.db, true)
	peer := probeMySQL(a.peer, true)
	leader, _ := a.leaderVal.Load().(string)
	leaderSelf := a.leaderSelf.Load()

	snap := &Snapshot{
		At: time.Now(), AtText: time.Now().Format(time.RFC3339),
		Node: a.cfg.Node, Leader: leader,
		LeaderIsSelf:  leaderSelf,
		MySQLProbeOK:  self.OK,
		ReadOnly:      self.RO, SuperReadOnly: self.SRO,
		ReplIO:        self.ReplIO, ReplSQL: self.ReplSQL,
		SourceHost:    self.Source,
		LagMs:         self.LagMs,
		PeerOK:        peer.OK, PeerReadOnly: peer.RO,
		PeerReplicaOK: peer.OK && peer.RO && peer.ReplSQL && peer.LagMs <= 3000,
		Epoch:         a.epoch.Load(), SemisyncOn: a.semisyncOn.Load(), Frozen: a.frozen.Load(),
	}
	if ts := a.writeOKAt.Load(); ts > 0 {
		snap.WriteProbeOKAt = time.Unix(0, ts).Format(time.RFC3339)
	}

	switch {
	case a.frozen.Load():
		snap.State = "FROZEN"
		snap.Reasons = []string{"frozen"}
	case !self.OK:
		snap.State = "SUSPECT"
		snap.Reasons = []string{"mysql_probe_failed"}
		if leaderSelf && a.mysqlDownTooLong() {
			log.Printf("[%s] 主库探测失败超过自救窗口，Resign", a.cfg.Node)
			a.resign()
		}
	case !leaderSelf && !self.RO:
		_ = execSQL(a.db, "SET GLOBAL super_read_only=1", "SET GLOBAL read_only=1")
		snap.State = "SPLIT_BRAIN"
		snap.Reasons = []string{"read_only=0_without_leadership"}
		log.Printf("[%s] 未持领导权却可写，已强制自降级", a.cfg.Node)
	case leaderSelf:
		if self.RO || self.SRO {
			if a.fencePeer(peer) {
				if err := a.promote(); err != nil {
					log.Printf("[%s] 提升失败: %v", a.cfg.Node, err)
					snap.State = "FAILOVER"
					snap.Reasons = []string{"promote_failed"}
				} else {
					ep := a.epoch.Add(1)
					log.Printf("[%s] 已提升为主库 epoch=%d", a.cfg.Node, ep)
					snap.Epoch = ep
					snap.ReadOnly, snap.SuperReadOnly = false, false
				}
			} else {
				snap.State = "FAILOVER"
				snap.Reasons = []string{"fence_pending"}
			}
		}
		if snap.State == "" {
			if peer.OK && peer.RO && peer.ReplSQL {
				snap.State = "HEALTHY"
			} else {
				snap.State = "DEGRADED"
			}
			a.writeProbeIfNeed()
			a.semisyncManage(peer)
		}
	default:
		if self.RO {
			snap.State = "REPLICA"
			snap.Role = "replica"
			if leader != "" && leader != a.cfg.Node {
				if a.ensureReplica(leader, self) && !self.ReplSQL {
					snap.State = "RECOVERING"
				}
			}
		} else {
			_ = execSQL(a.db, "SET GLOBAL super_read_only=1", "SET GLOBAL read_only=1")
			snap.State = "DEMOTING"
		}
	}
	if snap.State == "" {
		snap.State = "INIT"
	}
	if !snap.ReadOnly {
		snap.Role = "master"
	}
	a.snap.Store(snap)
}

func (a *Agent) mysqlDownTooLong() bool {
	ts := a.becameAt.Load()
	return ts > 0 && time.Since(time.Unix(0, ts)) > 15*time.Second
}

func (a *Agent) writeProbeIfNeed() {
	if time.Since(time.Unix(0, a.writeOKAt.Load())) < time.Duration(a.cfg.WriteProbe)*time.Second {
		return
	}
	err := execSQL(a.db, "INSERT INTO ha_meta.heartbeat (id, ts, server_id) VALUES (1, NOW(6), @@global.server_id) ON DUPLICATE KEY UPDATE ts=NOW(6), server_id=@@global.server_id")
	if err == nil {
		a.writeOKAt.Store(time.Now().UnixNano())
	}
}

func (a *Agent) semisyncManage(peer probe) {
	want := peer.OK && peer.RO && peer.ReplSQL
	if want == a.semisyncOn.Load() {
		return
	}
	val := "OFF"
	if want {
		val = "ON"
	}
	if err := execSQL(a.db, "SET GLOBAL rpl_semi_sync_source_enabled="+val); err == nil {
		a.semisyncOn.Store(want)
		log.Printf("[%s] 半同步切到 %s（副本健康=%v）", a.cfg.Node, val, want)
	}
}

func (a *Agent) fencePeer(peer probe) bool {
	if a.cfg.PeerDSN == "" {
		return true
	}
	if !peer.OK {
		ts := a.becameAt.Load()
		if ts > 0 && time.Since(time.Unix(0, ts)) >= time.Duration(a.cfg.PromoteMargin)*time.Second {
			return true
		}
		return false
	}
	if peer.RO {
		return true
	}
	log.Printf("[%s] 对端仍可写，执行 SQL 软围栏", a.cfg.Node)
	var lastErr error
	for i := 0; i < 3; i++ {
		lastErr = execSQL(a.peer, "SET GLOBAL super_read_only=1", "SET GLOBAL read_only=1")
		if lastErr == nil {
			time.Sleep(200 * time.Millisecond)
			if p2 := probeMySQL(a.peer, false); !(p2.OK && !p2.RO) {
				return true
			}
			lastErr = fmt.Errorf("围栏后对端仍可写")
		}
		time.Sleep(500 * time.Millisecond)
	}
	log.Printf("[%s] 软围栏失败（%v），进入 FROZEN，需人工 POST /admin/unfreeze", a.cfg.Node, lastErr)
	a.frozen.Store(true)
	return false
}

// handleUnfreeze 提供设计 §6.5 unfreeze 的 HTTP 等价入口（需 X-HA-Token 与 ADMIN_TOKEN 一致）
func (a *Agent) handleUnfreeze(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if a.cfg.AdminToken == "" || r.Header.Get("X-HA-Token") != a.cfg.AdminToken {
		w.WriteHeader(http.StatusForbidden)
		_, _ = w.Write([]byte(`{"error":"forbidden"}`))
		return
	}
	a.frozen.Store(false)
	log.Printf("[%s] 人工解除 FROZEN", a.cfg.Node)
	w.Header().Set("Content-Type", "application/json")
	_, _ = w.Write([]byte(`{"frozen":false}`))
}

func (a *Agent) promote() error {
	if err := execSQL(a.db, "STOP REPLICA"); err != nil {
		log.Printf("[%s] STOP REPLICA: %v（非副本可忽略）", a.cfg.Node, err)
	}
	if err := execSQL(a.db, "RESET REPLICA ALL"); err != nil {
		log.Printf("[%s] RESET REPLICA ALL: %v（非副本可忽略）", a.cfg.Node, err)
	}
	if err := execSQL(a.db, "SET GLOBAL super_read_only=0", "SET GLOBAL read_only=0"); err != nil {
		return err
	}
	if err := execSQL(a.db, "INSERT INTO ha_meta.heartbeat (id, ts, server_id) VALUES (1, NOW(6), @@global.server_id) ON DUPLICATE KEY UPDATE ts=NOW(6), server_id=@@global.server_id"); err != nil {
		// fail-closed：写探针不通说明本机 MySQL 实际写不了，回退到只读，下一轮再试
		_ = execSQL(a.db, "SET GLOBAL super_read_only=1", "SET GLOBAL read_only=1")
		return fmt.Errorf("写探针失败: %w", err)
	}
	a.writeOKAt.Store(time.Now().UnixNano())
	return nil
}

func (a *Agent) ensureReplica(leader string, self probe) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	if self.Source == leader && (self.ReplIO || self.ReplSQL) {
		return true
	}
	if time.Since(a.lastReplTry) < 5*time.Second {
		return false
	}
	a.lastReplTry = time.Now()
	stmts := []string{
		"STOP REPLICA",
		// RESET 清掉上一轮遗留的 applier metadata，否则 START REPLICA 会报 1872
		"RESET REPLICA ALL",
		fmt.Sprintf("CHANGE REPLICATION SOURCE TO SOURCE_HOST='%s', SOURCE_PORT=3306, SOURCE_USER='%s', SOURCE_PASSWORD='%s', SOURCE_AUTO_POSITION=1, SOURCE_CONNECT_RETRY=10, SOURCE_RETRY_COUNT=86400", leader, a.cfg.ReplUser, a.cfg.ReplPass),
		"START REPLICA",
	}
	for _, s := range stmts {
		if err := execSQL(a.db, s); err != nil {
			log.Printf("[%s] 建链失败: %v", a.cfg.Node, err)
			return false
		}
	}
	log.Printf("[%s] 已建立复制链路 <- %s", a.cfg.Node, leader)
	return true
}

func (a *Agent) resign() {
	select {
	case a.resignCh <- struct{}{}:
	default:
	}
}

func deny(w http.ResponseWriter, s *Snapshot, reasons ...string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(503)
	if s != nil {
		s.Reasons = append(s.Reasons, reasons...)
	} else {
		s = &Snapshot{Reasons: reasons}
	}
	_ = json.NewEncoder(w).Encode(s)
}

func allow(w http.ResponseWriter, s *Snapshot) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(200)
	_ = json.NewEncoder(w).Encode(s)
}

func (a *Agent) handleRW(w http.ResponseWriter, r *http.Request) {
	s := a.snap.Load()
	if s == nil || time.Since(s.At) > 3*time.Second {
		deny(w, s, "snapshot_stale")
		return
	}
	switch {
	case !s.MySQLProbeOK:
		deny(w, s, "mysql_probe_failed")
		return
	case s.ReadOnly || s.SuperReadOnly:
		deny(w, s, "read_only")
		return
	case !s.LeaderIsSelf:
		deny(w, s, "not_leader")
		return
	case s.State == "FROZEN" || s.State == "SPLIT_BRAIN":
		deny(w, s, "frozen")
		return
	}
	ts, _ := time.Parse(time.RFC3339, s.WriteProbeOKAt)
	if s.WriteProbeOKAt == "" || time.Since(ts) > 10*time.Second {
		deny(w, s, "write_probe_stale")
		return
	}
	allow(w, s)
}

func (a *Agent) handleRO(w http.ResponseWriter, r *http.Request) {
	s := a.snap.Load()
	if s == nil || time.Since(s.At) > 3*time.Second {
		deny(w, s, "snapshot_stale")
		return
	}
	if !s.MySQLProbeOK {
		deny(w, s, "mysql_probe_failed")
		return
	}
	if s.ReadOnly {
		if !(s.ReplIO && s.ReplSQL) {
			deny(w, s, "replica_not_running")
			return
		}
		if s.LagMs > 3000 {
			deny(w, s, fmt.Sprintf("lag_%dms>3000ms", s.LagMs))
			return
		}
		allow(w, s)
		return
	}
	if !s.PeerReplicaOK {
		allow(w, s)
		return
	}
	deny(w, s, "has_healthy_replica")
}

func (a *Agent) handleStatus(w http.ResponseWriter, r *http.Request) {
	s := a.snap.Load()
	w.Header().Set("Content-Type", "application/json")
	if s == nil {
		w.WriteHeader(503)
		_, _ = w.Write([]byte(`{"state":"INIT"}`))
		return
	}
	_ = json.NewEncoder(w).Encode(s)
}

func (a *Agent) handleMetrics(w http.ResponseWriter, r *http.Request) {
	s := a.snap.Load()
	if s == nil {
		return
	}
	b := func(v bool) int {
		if v {
			return 1
		}
		return 0
	}
	w.Header().Set("Content-Type", "text/plain; version=0.0.4")
	fmt.Fprintf(w, "ha_agent_mysql_up{node=%q} %d\n", s.Node, b(s.MySQLProbeOK))
	fmt.Fprintf(w, "ha_agent_read_only{node=%q} %d\n", s.Node, b(s.ReadOnly))
	fmt.Fprintf(w, "ha_agent_leader{node=%q} %d\n", s.Node, b(s.LeaderIsSelf))
	fmt.Fprintf(w, "ha_agent_lag_ms{node=%q} %d\n", s.Node, s.LagMs)
	fmt.Fprintf(w, "ha_agent_epoch{node=%q} %d\n", s.Node, s.Epoch)
}

func main() {
	cfg := loadConfig()
	log.SetFlags(log.LstdFlags | log.Lmicroseconds)
	log.Printf("ha-agent node=%s peer=%s etcd=%v listen=%s", cfg.Node, cfg.Peer, cfg.Etcd, cfg.Listen)

	a := &Agent{cfg: cfg, resignCh: make(chan struct{}, 1)}
	a.db = openDB(cfg.MyDSN)
	a.peer = openDB(cfg.PeerDSN)
	a.leaderVal.Store("")
	a.semisyncOn.Store(true)

	mux := http.NewServeMux()
	mux.HandleFunc("/health/rw", a.handleRW)
	mux.HandleFunc("/health/ro", a.handleRO)
	mux.HandleFunc("/status", a.handleStatus)
	mux.HandleFunc("/metrics", a.handleMetrics)
	mux.HandleFunc("/admin/unfreeze", a.handleUnfreeze)
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write([]byte("ok")) })
	go func() {
		srv := &http.Server{Addr: cfg.Listen, Handler: mux, ReadHeaderTimeout: 2 * time.Second}
		if err := srv.ListenAndServe(); err != nil {
			log.Fatalf("http: %v", err)
		}
	}()

	ctx := context.Background()
	cli, err := clientv3.New(clientv3.Config{Endpoints: cfg.Etcd, DialTimeout: 2 * time.Second})
	if err != nil {
		log.Fatalf("etcd: %v", err)
	}
	defer cli.Close()

	// 选主循环：Campaign 成功后必须持有会话直到让位或租约丢失。
	go func() {
		for {
			sess, err := concurrency.NewSession(cli, concurrency.WithTTL(cfg.LeaseTTL))
			if err != nil {
				log.Printf("etcd 会话建立失败: %v", err)
				a.leaderSelf.Store(false)
				time.Sleep(2 * time.Second)
				continue
			}
			done := sess.Done()
			el := concurrency.NewElection(sess, "/mysql-ha/election/leader")
			if err := el.Campaign(ctx, cfg.Node); err != nil {
				log.Printf("[%s] 竞选失败: %v", cfg.Node, err)
				a.leaderSelf.Store(false)
				_ = sess.Close()
				time.Sleep(2 * time.Second)
				continue
			}
			a.becameAt.Store(time.Now().UnixNano())
			a.leaderSelf.Store(true)
			log.Printf("[%s] 获得领导权，租约 %ds", cfg.Node, cfg.LeaseTTL)

			select {
			case <-a.resignCh:
				log.Printf("[%s] 主动让位", cfg.Node)
				a.leaderSelf.Store(false)
				rctx, rcancel := context.WithTimeout(ctx, 2*time.Second)
				_ = el.Resign(rctx)
				rcancel()
				_ = sess.Close()
			case <-done:
				// 租约丢失：2s 内自降级，然后退出让容器重启（等价 systemd Restart=always）
				log.Printf("[%s] etcd 租约丢失，自降级并退出", cfg.Node)
				a.leaderSelf.Store(false)
				_ = execSQL(a.db, "SET GLOBAL super_read_only=1", "SET GLOBAL read_only=1")
				time.Sleep(300 * time.Millisecond)
				os.Exit(2)
			}
		}
	}()

	go func() {
		sess, err := concurrency.NewSession(cli, concurrency.WithTTL(cfg.LeaseTTL))
		if err != nil {
			log.Printf("observer session: %v", err)
			return
		}
		el := concurrency.NewElection(sess, "/mysql-ha/election/leader")
		for {
			c, cancel := context.WithTimeout(ctx, 2*time.Second)
			if resp, err := el.Leader(c); err == nil && len(resp.Kvs) > 0 {
				a.leaderVal.Store(string(resp.Kvs[0].Value))
			}
			cancel()
			time.Sleep(time.Second)
		}
	}()

	tk := time.NewTicker(time.Second)
	for range tk.C {
		func() {
			defer func() {
				if r := recover(); r != nil {
					log.Printf("tick panic: %v", r)
					a.frozen.Store(true)
				}
			}()
			a.tick()
		}()
	}
}
