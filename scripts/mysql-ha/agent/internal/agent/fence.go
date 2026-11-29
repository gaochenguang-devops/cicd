package agent

import (
	"context"
	"database/sql"
	"fmt"
	"log/slog"
	"os/exec"
	"strings"
	"time"

	"mysql-ha-agent/internal/config"
	"mysql-ha-agent/internal/mysqldb"
)

// Fencer 是对端隔离手段。当前实现三种：
//   - SQL：把对端置为只读（单机验证环境唯一可行的手段，L1）
//   - Exec：执行外部命令停掉对端 mysqld（生产 L2，接口预留）
//   - None：不做围栏（调试用，等于放弃双主保护）
type Fencer interface {
	Name() string
	// Fence 执行围栏并自证效果：返回 nil 表示对端已确认不可写。
	Fence(ctx context.Context) error
}

func (a *Agent) initFencer() {
	switch a.Cfg.FenceMode {
	case config.FenceExec:
		a.fencer = execFencer{cmd: a.Cfg.FenceCmd, peer: a.Cfg.Peer}
	case config.FenceNone:
		a.fencer = noneFencer{}
		a.Log.Warn("FENCE_MODE=none：已关闭双主保护，仅可用于调试")
	default:
		a.fencer = sqlFencer{db: a.Peer, log: a.Log}
	}
}

// ── SQL 软围栏（L1）───────────────────────────────────────────────────────

type sqlFencer struct {
	db  *sql.DB
	log *slog.Logger
}

func (s sqlFencer) Name() string { return "sql" }

func (s sqlFencer) Fence(ctx context.Context) error {
	if s.db == nil {
		return fmt.Errorf("无对端连接")
	}
	var lastErr error
	for i := 0; i < 3; i++ {
		lastErr = mysqldb.SetReadOnly(ctx, s.db, true)
		if lastErr == nil {
			time.Sleep(200 * time.Millisecond)
			p := mysqldb.ProbeMySQL(ctx, s.db, false)
			if p.OK && p.RO {
				return nil
			}
			lastErr = fmt.Errorf("围栏后对端仍可写（probe_ok=%v ro=%v）", p.OK, p.RO)
		}
		time.Sleep(500 * time.Millisecond)
	}
	return lastErr
}

// ── 外部命令围栏（L2，生产用）────────────────────────────────────────────

type execFencer struct {
	cmd  string
	peer string
}

func (e execFencer) Name() string { return "exec" }

func (e execFencer) Fence(ctx context.Context) error {
	if e.cmd == "" {
		return fmt.Errorf("FENCE_CMD 为空")
	}
	// 命令模板里用 %s 占位对端地址，例如：
	//   ssh root@%s 'systemctl stop mysqld'
	c := strings.ReplaceAll(e.cmd, "%s", e.peer)
	out, err := exec.CommandContext(ctx, "/bin/sh", "-c", c).CombinedOutput()
	if err != nil {
		return fmt.Errorf("围栏命令失败: %w, output=%s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

// ── 空围栏（调试）────────────────────────────────────────────────────────

type noneFencer struct{}

func (noneFencer) Name() string                { return "none" }
func (noneFencer) Fence(context.Context) error { return nil }

// setReadOnly 是本包内对 SetReadOnly 的薄封装，方便在多个文件复用。
func setReadOnly(ctx context.Context, a *Agent) error {
	return mysqldb.SetReadOnly(ctx, a.Self, true)
}
