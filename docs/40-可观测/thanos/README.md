---
title: thanos 总览
service: thanos
type: design
env: [all]
version: 0.36.1
status: active
owner: 高晨光
updated: 2026-12-13
---

# thanos

入口：`https://thanos.corp.local`　｜　命名空间：`monitoring`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v0.36.1（query/store/compactor + sidecar） |
| 部署清单 | `manifests/monitoring/` |
| 依赖 | MinIO（`bitnami/minio`）、Prometheus 侧 sidecar |
| 备份覆盖 | 见 `10-平台基础/backup/08-design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 对象存储长期保留；compactor 必须单实例，不能并行跑两份 |

## 文档索引

### 说明（01-guide/）

- [thanos-说明](01-guide/thanos-说明.md) — 长期存储与统一查询，为什么和 Prometheus 同时挂 Grafana

### 使用（03-usage/）

- [thanos-使用手册](03-usage/thanos-使用手册.md) — 查跨月历史、看 /stores、清老块

### 安装部署（02-install/）

- [Prometheus改造Thanos长期存储](02-install/Prometheus改造Thanos长期存储.md) — ┌──────────────────────── Pod: prometheus (2/2) ───────────────────────┐

### 回退方案（05-rollback/）

- [Thanos-回退](05-rollback/Thanos-回退.md) — 对象存储只追加，回退相对安全；风险在 compactor 单实例与 Prometheus tsdb 不可降级

### 关联与对接（09-interop/）

- [thanos-对接](09-interop/thanos-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

