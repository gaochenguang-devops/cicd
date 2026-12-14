---
title: 备份运维手册
service: backup
type: ops
env: [dev, test, prod]
version: v1
status: active
owner: Morning
updated: 2026-12-14
paths: scripts/backup/
---

# 备份运维手册

> **一句话现状**：备份目录有 793M 历史产物，但**没有 CronJob、没有 systemd timer 在做定期备份**（已知缺口）。当前这份手册的第一件事，就是把"手工备份"变成"有节奏、有校验、有演练"的例行动作。

## 1. 备份什么、不备份什么

| 必备（丢了要重装） | 怎么备 | 不备（可重建） |
| --- | --- | --- |
| etcd | `etcdctl snapshot save` | 容器镜像（Harbor 里还有） |
| GitLab（代码 + 元数据） | `gitlab-backup create` + `/etc/gitlab` | 构建缓存 |
| Harbor（数据库 + registry 目录） | `pg_dump` + `tar /data/harbor/registry` | 已 GC 的镜像层 |
| Keycloak（realm/用户/客户端） | `pg_dump` keycloak 库 | 会话 |
| SonarQube | `pg_dump` + `tar` 扩展目录 | 扫描临时文件 |
| Artifactory / Nexus / OpenProject | 各自 DB dump + 数据目录 | 缓存、临时索引 |
| Longhorn 卷 | 快照（本地） | — |

> 备份的判据不是"我跑了命令"，是**"我能从它恢复出一个能登录的系统"**。没演练过的备份等于没有备份。

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 今天有产物吗 | `ls -lt /data/backups \| head -10` | 最新文件时间戳 ≤ 24 小时 | 没有就立刻手工补一次 |
| 2 | 产物大小正常吗 | `du -sh /data/backups/*` | 与上周同类型差距 < 20% | 突然变小 = 备份中断或库空了 |
| 3 | 空间够不够 | `df -h /data` | < 80% | 先清 `backups/` 里超过保留期的 |
| 4 | 数据库可连 | `psql`/`mysql` 各自探活 | 能连 | 连不上先修库，备份必然失败 |
| 5 | 校验和 | 对比 `md5sum.txt` | 一致 | 不一致说明拷贝过程被截断 |

## 3. 手工备份（没有调度时就用这个）

```bash
# etcd 快照（最优先，控制面全在这）
ETCDCTL_API=3 etcdctl snapshot save /data/backups/etcd-$(date +%F).db \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key
etcdctl snapshot status /data/backups/etcd-$(date +%F).db -w table   # 确认 hash 与 revision

# GitLab
gitlab-backup create SKIP=builds,artifacts
tar czf /data/backups/gitlab-etc-$(date +%F).tar.gz /etc/gitlab

# PostgreSQL 类（keycloak / sonar / artifactory / openproject / harbor）
kubectl -n <ns> exec <pg-pod> -- pg_dump -U <user> <db> | gzip > /data/backups/<db>-$(date +%F).sql.gz

# Harbor registry 目录（数据量大，优先用 Harbor 自带 GC 后的快照）
tar czf /data/backups/harbor-registry-$(date +%F).tar.gz -C /data/harbor registry
```

## 4. 校验（每次备份后立刻做）

```bash
cd /data/backups
md5sum *.gz *.db *.tar.gz > md5sum.txt
md5sum -c md5sum.txt
```

另外两条硬校验：

- `etcdctl snapshot status` 能读出 revision，说明快照完整
- `gzip -t <db>.sql.gz` 不报错，说明压缩包没截断

## 5. 保留策略

| 类型 | 保留 | 理由 |
| --- | --- | --- |
| etcd 快照 | 最近 7 天 + 每月 1 份 | 恢复窗口只需要最近几天 |
| 数据库 dump | 最近 14 天 + 每月 1 份 | 覆盖"上周改坏了"的场景 |
| GitLab / Harbor 全量 | 每月 1 份 | 体积大，季度级恢复才用 |
| 演练用临时副本 | 用过即删 | 别让它挤占空间 |

清理：

```bash
find /data/backups -name '*.gz' -mtime +14 -delete
find /data/backups -name 'etcd-*.db' -mtime +7 -delete
```

## 6. 恢复演练（每季一次，选一个产品）

| 步骤 | 动作 | 通过标准 |
| --- | --- | --- |
| 1 | 选一个非核心产品（建议 SonarQube） | — |
| 2 | 在临时命名空间起一个空实例 | Pod Running |
| 3 | 导入最近一份 dump | 无报错 |
| 4 | 登录验证数据 | 能看到历史项目/规则 |
| 5 | 记录耗时与坑 | 写回本文档 §7 |

## 7. 演练记录

| 日期 | 对象 | 备份文件 | 耗时 | 结果 | 备注 |
| --- | --- | --- | --- | --- | --- |
| — | — | — | — | 尚未演练 | 这是当前最大的风险项 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 巡检 5 项 |
| 每周 | 清理超保留期产物；核对 `/data/backups` 增长 |
| 每月 | 全量备份一次（GitLab + Harbor）；`md5sum -c` 全量校验 |
| 每季 | 恢复演练 1 次；更新本文档 §7 |

## 9. 待补的自动化（建议方案）

当前没有调度，建议补一个 CronJob（K8s 内）或 systemd timer（宿主），要点：

- 每天 02:00 跑 etcd + 各数据库 dump
- 跑完自动 `md5sum` 并写 `manifest.txt`
- 失败时推一条告警到 Alertmanager（`amtool alert add` 或直接 POST `/api/v2/alerts`）
- 保留策略用脚本内的 `find -mtime` 实现

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 备份文件 0 字节 | `ls -l` | 管道写失败、磁盘满 |
| `pg_dump` 报认证失败 | `kubectl get secret -n <ns>` | 口令轮换后脚本没更新 |
| etcd 快照 `snapshot status` 报错 | 重跑 `snapshot save` | 保存路径不可写或磁盘满 |
| 恢复后登录不了 | 查 `users` 表 / realm 导入 | 只恢复了业务库没恢复账号库 |