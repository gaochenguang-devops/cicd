# backup 脚本清单

本目录收录 `backup` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/backup/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：跳板/控制机，通过 ssh_exec 或直接 ssh root@192.168.200.12 执行
- 依赖工具：bash、kubectl、pg_dump/psql、tar、cron
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `130-backup.sh` | 安装/执行 | 跑一轮全量备份：etcd、MySQL、PG、配置、密钥，产物落 /data/backup | 集群可访问，磁盘剩余空间 ≥ 3 倍备份量 |
| 2 | `133-install-cron.sh` | 安装 | 把备份脚本装进 root crontab（每日 02:30） | 130 已成功跑通一次 |
| 3 | `132-verify.sh` | 检查 | 校验备份完整性：包可解、md5 一致、SQL 可读 | 已有至少一份当日备份 |
| 4 | `131-restore.sh` | 回退/恢复 | 按对象恢复，可选 etcd、mysql、pg、config | 恢复前已停写或已给当前状态打快照 |

## 3. 执行示例

```bash
# 远端跑一轮备份
python scripts\tools\ssh_exec.py "cd /data/backup && bash 130-backup.sh" --timeout 1800

# 本地校验最新备份目录
bash 132-verify.sh /data/backup/20261214-0230
```

## 4. 注意事项

- 131-restore.sh 是破坏性操作，先在测试命名空间演练，步骤见 `06-排障/` 下的恢复演练篇。
- 备份根目录已迁到 sde 盘挂载点，迁移脚本在 storage 产品的脚本目录。
