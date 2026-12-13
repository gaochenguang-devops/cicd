---
title: backup 对接
service: backup
type: interop
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/backup/
---

# backup 对接

## 1 我在链路里的位置

**横切关注点，不参与业务请求。** 我连所有有状态产品的存储层，没有人连我。

```
backup（定时任务 / 手工）
 ├── pg_dump → keycloak / sonarqube / openproject / artifactory / harbor-db
 ├── gitlab-backup create → GitLab
 ├── tar → /data/jenkins（排除 workspace、caches）
 ├── slapcat → openldap（podman）
 ├── Longhorn snapshot → 全部 PVC
 └── 输出目录 → /data/backup/（当前与源同盘 = 单点）
```

## 2 上下游

| 方向 | 对象 | 方式 | 说明 |
|---|---|---|---|
| 上游 | 各产品数据库 | `pg_dump` / 应用自带备份 | 逻辑备份，跨版本可恢复 |
| 上游 | Longhorn | 卷快照 | 物理备份，只能同版本恢复 |
| 上游 | 宿主 `/data` | tar | Jenkins / Prometheus |
| 下游 | 无 | — | 只被运维触发 |

## 3 对接细节

| 产品 | 备份命令要点 | 恢复验证 |
|---|---|---|
| Keycloak | `pg_dump -U keycloak keycloak` | 起一个临时 PG 导入，能进 Console |
| Harbor | `pg_dump` + registry 卷快照 | 镜像 tag 列表能对上 |
| GitLab | `gitlab-backup create` + 备份 `/etc/gitlab` | 恢复后能 clone |
| OpenProject | `pg_dump` + assets tar | 附件能打开 |
| SonarQube | `pg_dump`（数据量大时停服） | 项目列表在 |
| Artifactory | `pg_dump` + 卷快照 | 仓库能拉到包 |
| LDAP | `slapcat -n 0,1,2` | `slapadd` 后能 bind |
| Jenkins | tar（**必须排 `workspace/`、`caches/`**） | 起服务后 job 配置在 |

**必须排除的目录**：`workspace/`、`caches/`、`*.log`。不排除的话 tar 一个 Jenkins home 可能几十 GB，备份窗口撑爆磁盘。

## 4 关键配置

```bash
# 通用 pg_dump 模板（在对应 ns 里 exec 执行）
kubectl -n keycloak exec sts/keycloak-db -- \
  pg_dump -U keycloak -Fc keycloak > /data/backup/keycloak-$(date +%F).dump
# 看到什么算成功：文件大小 > 0 且 pg_restore -l 能列出表
```

## 5 自检

```bash
# ① 备份目录在长大（不是只有一个空目录）
ls -lh /data/backup/ | tail -5
# 看到什么算成功：最新文件日期是今天/昨天，大小合理

# ② 备份文件是有效的 pg 转储
pg_restore -l /data/backup/keycloak-2026-12-13.dump | head -3
# 看到什么算成功：列出 TOC 条目

# ③ 快照数量在增长
kubectl -n longhorn-system get snapshots.longhorn.io --no-headers | wc -l
# 看到什么算成功：数字 > 0

# ④ 恢复演练（季度，最小验证）
# 在临时库导入 → 查一张表 → 删临时库，步骤见备份方案文档
```

## 6 已知缺口

| 缺口 | 影响 | 处置 |
|---|---|---|
| 备份落在 `/data/backup`（与源同盘） | 盘坏 = 源和备份一起丢 | 必须有外部目标（S3/MinIO 或另一台机器） |
| 无自动 CronJob | 靠手工/脚本，容易漏 | 加 CronJob + 失败告警 |
| 从未做过完整恢复演练 | 不知道备份能不能用 | 季度演练，记录耗时 |

## 7 相关

- [backup 说明](../01-guide/backup-说明.md)
- [全栈备份与恢复方案](../08-design/全栈备份与恢复方案.md)
- [存储与备份对接](../../../70-关联与对接/interop/07-config/存储与备份对接.md)
- [storage 对接](../../storage/09-interop/storage-对接.md)
