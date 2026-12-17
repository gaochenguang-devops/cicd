## Harbor 仓库磁盘告警

现象：Harbor 所在 PVC 使用率 >85%，push 开始报 no space left on device。处置顺序：1) 先清理 /var/log 与旧的 jobservice 日志；2) truncate 掉大于 500MB 的 registry 层压缩包残留；3) 执行 registry garbage-collect 并加 --delete-untagged；4) 长期方案是给 Harbor 单独挂一块卷并配置保留策略 keep 30 天。

<!-- source: dir:harbor-disk.md | imported: 2026-12-17 10:42 -->
