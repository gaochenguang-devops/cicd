// Package logging 统一日志格式：JSON 行，带 node 字段，便于采集和 grep（P1-10）。
package logging

import (
	"log/slog"
	"os"
	"strings"
)

// New 返回结构化 logger。level 取 debug|info|warn|error。
func New(level, node string) *slog.Logger {
	var lv slog.Level
	switch strings.ToLower(level) {
	case "debug":
		lv = slog.LevelDebug
	case "warn":
		lv = slog.LevelWarn
	case "error":
		lv = slog.LevelError
	default:
		lv = slog.LevelInfo
	}
	h := slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: lv})
	// 关掉内置时间戳（JSON handler 默认带 time），保留字段干净
	return slog.New(h).With("node", node)
}
