// Package httpapi 暴露 HAProxy 探活与运维端点。
//
// 端点契约（与设计稿 §4.5 一致）：
//   GET  /health/rw   本机可承接写 → 200，否则 503
//   GET  /health/ro   本机可承接读 → 200，否则 503
//   GET  /status      完整快照（永远 200，便于排障）
//   GET  /metrics     Prometheus 文本
//   GET  /healthz     进程与快照新鲜度（>SNAPSHOT_MAX_AGE 返回 503，让 kubelet 重启）
//   POST /admin/unfreeze  需 X-HA-Token
package httpapi

import (
	"encoding/json"
	"fmt"
	"net/http"
	"time"

	"mysql-ha-agent/internal/agent"
	"mysql-ha-agent/internal/config"
	"mysql-ha-agent/internal/metrics"
	"mysql-ha-agent/internal/model"
)

// Server 组装所有 handler。
type Server struct {
	A   *agent.Agent
	Cfg config.Config
	Met *metrics.Metrics
}

// New 创建 server。
func New(a *agent.Agent, cfg config.Config, met *metrics.Metrics) *Server {
	return &Server{A: a, Cfg: cfg, Met: met}
}

// Handler 返回带路由的 http.Handler。
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/health/rw", s.handleRW)
	mux.HandleFunc("/health/ro", s.handleRO)
	mux.HandleFunc("/status", s.handleStatus)
	mux.HandleFunc("/metrics", s.handleMetrics)
	mux.HandleFunc("/healthz", s.handleHealthz)
	mux.HandleFunc("/admin/unfreeze", s.handleUnfreeze)
	return mux
}

func (s *Server) handleRW(w http.ResponseWriter, _ *http.Request) {
	snap := s.A.Snapshot()
	if stale(snap, s.Cfg.SnapshotMaxAge) {
		denySnap(w, snap, "snapshot_stale")
		return
	}
	switch {
	case !snap.MySQLProbeOK:
		denySnap(w, snap, "mysql_probe_failed")
	case snap.ReadOnly || snap.SuperReadOnly:
		denySnap(w, snap, "read_only")
	case !snap.LeaderIsSelf:
		denySnap(w, snap, "not_leader")
	case snap.State == model.StateFrozen || snap.State == model.StateSplitBrain:
		denySnap(w, snap, "frozen")
	default:
		ts, err := time.Parse(time.RFC3339, snap.WriteProbeOKAt)
		if snap.WriteProbeOKAt == "" || err != nil || time.Since(ts) > s.Cfg.WriteProbeMaxAge {
			denySnap(w, snap, "write_probe_stale")
			return
		}
		allowSnap(w, snap)
	}
}

func (s *Server) handleRO(w http.ResponseWriter, _ *http.Request) {
	snap := s.A.Snapshot()
	if stale(snap, s.Cfg.SnapshotMaxAge) {
		denySnap(w, snap, "snapshot_stale")
		return
	}
	if !snap.MySQLProbeOK {
		denySnap(w, snap, "mysql_probe_failed")
		return
	}
	if snap.ReadOnly {
		if !(snap.ReplIO && snap.ReplSQL) {
			denySnap(w, snap, "replica_not_running")
			return
		}
		// P0-4：副本必须从当前 leader 复制。旧主降级后可能还挂着指向旧源的链路，
		// 相对旧源"滞后 0"但对当前主库可能落后很多，不能拿来承接读。
		if snap.SourceHost == "" || snap.SourceHost != snap.Leader {
			denySnap(w, snap, "replica_source_mismatch")
			return
		}
		if snap.LagMs > 3000 {
			denySnap(w, snap, fmt.Sprintf("lag_%dms>3000ms", snap.LagMs))
			return
		}
		allowSnap(w, snap)
		return
	}
	// 本机是主库：只有存在健康副本时才把读流量让出去（设计稿 §4.5 的回落语义）
	if !snap.PeerReplicaOK {
		allowSnap(w, snap)
		return
	}
	denySnap(w, snap, "has_healthy_replica")
}

func (s *Server) handleStatus(w http.ResponseWriter, _ *http.Request) {
	snap := s.A.Snapshot()
	w.Header().Set("Content-Type", "application/json")
	if snap == nil {
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]string{"state": model.StateInit})
		return
	}
	_ = json.NewEncoder(w).Encode(snap)
}

func (s *Server) handleMetrics(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
	s.Met.Render(w, s.A.Snapshot())
}

func (s *Server) handleHealthz(w http.ResponseWriter, _ *http.Request) {
	snap := s.A.Snapshot()
	w.Header().Set("Content-Type", "application/json")
	if stale(snap, s.Cfg.SnapshotMaxAge) {
		w.WriteHeader(http.StatusServiceUnavailable)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ok": false, "reason": "snapshot_stale",
			"frozen": s.A.Frozen(),
		})
		return
	}
	_ = json.NewEncoder(w).Encode(map[string]any{
		"ok": true,
		"node": s.Cfg.Node,
		"version": s.Cfg.Version,
		"state": snap.State,
		"frozen": snap.Frozen,
		"snapshot_age_ms": time.Since(snap.At).Milliseconds(),
	})
}

func (s *Server) handleUnfreeze(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		_ = json.NewEncoder(w).Encode(map[string]string{"error": "method_not_allowed"})
		return
	}
	if !s.A.Unfreeze(r.Header.Get("X-HA-Token")) {
		w.WriteHeader(http.StatusForbidden)
		_ = json.NewEncoder(w).Encode(map[string]string{"error": "forbidden"})
		return
	}
	_ = json.NewEncoder(w).Encode(map[string]any{"frozen": false})
}

func stale(s *model.Snapshot, maxAge time.Duration) bool {
	return s == nil || time.Since(s.At) > maxAge
}

func denySnap(w http.ResponseWriter, s *model.Snapshot, reasons ...string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusServiceUnavailable)
	// copy-on-write：绝不修改共享快照（P1-6）
	_ = json.NewEncoder(w).Encode(s.WithReasons(reasons...))
}

func allowSnap(w http.ResponseWriter, s *model.Snapshot) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(s)
}
