---
title: storage 总览
service: storage
type: design
env: [all]
version: 1.12.2
status: active
owner: 高晨光
updated: 2026-12-13
---

# storage

入口：`https://longhorn.corp.local`　｜　命名空间：`longhorn-system`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v1.12.2（chart `longhorn-108.4.1+up1.12.2`） |
| 部署清单 | `manifests/infra/` |
| 依赖 | 宿主机 `/var/lib/longhorn`、iSCSI |
| 备份覆盖 | 见 `10-平台基础/backup/08-design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 承托 ES 10Gi、Jaeger 5Gi 两个卷；副本数受磁盘水位限制 |

## 文档索引

### 说明（01-guide/）

- [storage-说明](01-guide/storage-说明.md) — Longhorn / local PV / hostPath 三类的边界与选型

### 使用（03-usage/）

- [storage-使用手册](03-usage/storage-使用手册.md) — 扩 PVC、看卷状态、磁盘满怎么腾、卷卡 attach 怎么修

### 使用与排障（06-runbook/）

- [磁盘容量治理](06-runbook/磁盘容量治理.md) — 清理后 NodeDiskUsageHigh 立即归零（Prometheus ALERTS{alertname="NodeDiskUsageHig…
- [节点磁盘扩容与容器存储迁移](06-runbook/节点磁盘扩容与容器存储迁移.md) — mkfs.xfs -f -L ctrdata /dev/sdb

### 关联与对接（09-interop/）

- [storage-对接](09-interop/storage-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

## 缺口

- 无 `02-install/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `rollback/`：出问题没有回退路径

