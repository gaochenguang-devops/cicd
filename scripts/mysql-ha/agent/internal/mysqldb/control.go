package mysqldb

import (
	"context"
	"database/sql"
	"fmt"
)

// HeartbeatUpsert 是写探针语句：用 UPSERT 保证幂等，不会因为重复执行而报错。
const HeartbeatUpsert = "INSERT INTO ha_meta.heartbeat (id, ts, server_id) VALUES (1, NOW(6), @@global.server_id) " +
	"ON DUPLICATE KEY UPDATE ts=NOW(6), server_id=@@global.server_id"

// SetReadOnly 幂等设置只读（含 super_read_only，保证连 root 也写不进去）。
func SetReadOnly(ctx context.Context, db *sql.DB, on bool) error {
	v := "0"
	if on {
		v = "1"
	}
	return Exec(ctx, db, "SET GLOBAL super_read_only="+v, "SET GLOBAL read_only="+v)
}

// Promote 执行提升动作：
//  1. 清掉本机可能残留的复制链路（STOP/RESET，失败可忽略）
//  2. 置为可写
//  3. 立刻做一次写探针；失败则回退只读并返回错误（fail-closed）
//
// 调用方负责在调用前完成围栏与二次确认。
func Promote(ctx context.Context, db *sql.DB) error {
	if err := Exec(ctx, db, "STOP REPLICA"); err != nil {
		// 非副本角色会报错，属于预期
	}
	if err := Exec(ctx, db, "RESET REPLICA ALL"); err != nil {
		// 同上
	}
	if err := SetReadOnly(ctx, db, false); err != nil {
		return err
	}
	if err := Exec(ctx, db, HeartbeatUpsert); err != nil {
		_ = SetReadOnly(ctx, db, true)
		return fmt.Errorf("写探针失败: %w", err)
	}
	return nil
}

// EnsureReplica 把本机建链到 source。顺序固定为 STOP → RESET ALL → CHANGE → START，
// 避免旧 applier metadata 导致的 Error 1872。
func EnsureReplica(ctx context.Context, db *sql.DB, source, user, pass string) error {
	stmts := []string{
		"STOP REPLICA",
		"RESET REPLICA ALL",
		fmt.Sprintf("CHANGE REPLICATION SOURCE TO SOURCE_HOST='%s', SOURCE_PORT=3306, "+
			"SOURCE_USER='%s', SOURCE_PASSWORD='%s', SOURCE_AUTO_POSITION=1, "+
			"SOURCE_CONNECT_RETRY=10, SOURCE_RETRY_COUNT=86400", source, user, pass),
		"START REPLICA",
	}
	for _, s := range stmts {
		if err := Exec(ctx, db, s); err != nil {
			return fmt.Errorf("建链失败: %w", err)
		}
	}
	return nil
}

// SetSemisync 切换半同步源端开关。失败返回错误，由调用方决定是否重试。
func SetSemisync(ctx context.Context, db *sql.DB, on bool) error {
	v := "OFF"
	if on {
		v = "ON"
	}
	return Exec(ctx, db, "SET GLOBAL rpl_semi_sync_source_enabled="+v)
}

// WriteProbe 单独执行一次写探针，成功返回 nil。
func WriteProbe(ctx context.Context, db *sql.DB) error {
	return Exec(ctx, db, HeartbeatUpsert)
}
