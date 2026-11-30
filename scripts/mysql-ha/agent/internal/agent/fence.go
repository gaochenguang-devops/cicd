package agent

import (
	"context"
	"database/sql"
	"fmt"
	"log/slog"
	"time"

	"mysql-ha-agent/internal/config"
	"mysql-ha-agent/internal/mysqldb"
)

// Fencer 是"阻止对端继续可写"的唯一手段。
//
// 职责边界（按需求明确）：Agent 只负责本机 MySQL 的健康与角色，
// 不通过 SSH / 外部命令去停对端进程。因此这里只保留 SQL 围栏：
// 连到对端 mysqld 执行 SET read_only=1，并自证"对端已不可写"。
type Fencer interface {
	Name() string
	// Fence 执行围栏并自证效果：返回 nil 表示对端已确认不可写。
	Fence(ctx context.Context) error
}

func (a *Agent) initFencer() {
	if a.Cfg.FenceMode == config.FenceNone {
		a.fencer = noneFencer{}
		a.Log.Warn("FENCE_MODE=none：已关闭双主保护，仅可用于调试")
		return
	}
	a.fencer = sqlFencer{db: a.Peer, log: a.Log}
}

// sqlFencer 通过 SQL 把对端置为只读（L1 软围栏）：不碰进程、不跨机执行命令。
type sqlFencer struct {
	db  *sql.DB
	log *slog.Logger
}

func (s sqlFencer) Name() string { return config.FenceSQL }

func (s sqlFencer) Fence(ctx context.Context) error {
	if s.db == nil {
		return fmt.Errorf("无对端连接")
	}
	var lastErr error
	for i := 0; i < 3; i++ {
		lastErr = mysqldb.SetReadOnly(ctx, s.db, true)
		if lastErr == nil {
			sleepCtx(ctx, 200*time.Millisecond)
			p := mysqldb.ProbeMySQL(ctx, s.db, false)
			if !p.OK || !p.RO {
				lastErr = fmt.Errorf("围栏后对端仍可写（probe_ok=%v ro=%v）", p.OK, p.RO)
				sleepCtx(ctx, 500*time.Millisecond)
				continue
			}
			// P0-5：read_only 只挡"新语句"，已开启的事务仍可提交。
			// 必须等活跃事务排空，否则那笔提交会落在新主之外（双写/丢事务）。
			if err := mysqldb.WaitNoActiveTrx(ctx, s.db, 3*time.Second); err != nil {
				lastErr = err
				if s.log != nil {
					s.log.Warn("围栏后对端仍有活跃事务", "err", err)
				}
				sleepCtx(ctx, 500*time.Millisecond)
				continue
			}
			return nil
		}
		sleepCtx(ctx, 500*time.Millisecond)
	}
	return lastErr
}

// sleepCtx 可被取消的 sleep：进程退出/ctx 取消时不该被 2s 的围栏等待拖住。
func sleepCtx(ctx context.Context, d time.Duration) {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
	case <-t.C:
	}
}

// noneFencer 不做任何围栏，仅调试用。
type noneFencer struct{}

func (noneFencer) Name() string                { return config.FenceNone }
func (noneFencer) Fence(context.Context) error { return nil }

// setReadOnly 是本包内对 SetReadOnly 的薄封装，方便在多个文件复用。
func setReadOnly(ctx context.Context, a *Agent) error {
	return mysqldb.SetReadOnly(ctx, a.Self, true)
}
