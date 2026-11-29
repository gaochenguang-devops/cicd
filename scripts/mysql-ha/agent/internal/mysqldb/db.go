// Package mysqldb 封装所有 MySQL 访问：连接、探针、控制动作、GTID 校验。
package mysqldb

import (
	"context"
	"database/sql"
	"fmt"
	"log/slog"
	"strings"
	"time"

	_ "github.com/go-sql-driver/mysql"
)

// Open 打开连接池；dsn 为空返回 nil。
func Open(dsn string, log *slog.Logger) *sql.DB {
	if dsn == "" {
		return nil
	}
	db, err := sql.Open("mysql", dsn)
	if err != nil {
		log.Error("open db", "err", err, "dsn", redact(dsn))
		return nil
	}
	db.SetMaxOpenConns(4)
	db.SetMaxIdleConns(2)
	db.SetConnMaxLifetime(time.Minute)
	db.SetConnMaxIdleTime(30 * time.Second)
	return db
}

// QueryOne 执行单行查询，返回 列名->字符串 的 map。空结果或出错返回 error。
func QueryOne(ctx context.Context, db *sql.DB, q string) (map[string]string, error) {
	if db == nil {
		return nil, fmt.Errorf("no db")
	}
	c, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	rows, err := db.QueryContext(c, q)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	cols, err := rows.Columns()
	if err != nil {
		return nil, err
	}
	if !rows.Next() {
		if err := rows.Err(); err != nil {
			return nil, err
		}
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
	m := make(map[string]string, len(cols))
	for i, c := range cols {
		m[c] = string(vals[i])
	}
	return m, nil
}

// Exec 按顺序执行一批语句。MySQL 重启后连接池里可能残留失效连接，
// 这里对 invalid/bad connection 重试一次，避免把瞬时坏连接当成致命错误。
func Exec(ctx context.Context, db *sql.DB, stmts ...string) error {
	if db == nil {
		return fmt.Errorf("no db")
	}
	var err error
	for attempt := 0; attempt < 2; attempt++ {
		c, cancel := context.WithTimeout(ctx, 3*time.Second)
		err = nil
		for _, s := range stmts {
			if _, e := db.ExecContext(c, s); e != nil {
				err = fmt.Errorf("%s: %w", s, e)
				break
			}
		}
		cancel()
		if err == nil {
				return nil
		}
		if !isConnErr(err) {
			return err
		}
		time.Sleep(300 * time.Millisecond)
	}
	return err
}

func isConnErr(err error) bool {
	if err == nil {
		return false
	}
	msg := err.Error()
	return strings.Contains(msg, "invalid connection") ||
		strings.Contains(msg, "bad connection") ||
		strings.Contains(msg, "connection refused") ||
		strings.Contains(msg, "broken pipe")
}

// redact 把 DSN 中的密码替换成 ***。
func redact(dsn string) string {
	if i := strings.Index(dsn, ":"); i >= 0 {
		if j := strings.Index(dsn, "@"); j > i {
			return dsn[:i+1] + "***" + dsn[j:]
		}
	}
	return dsn
}
