---
title: jaeger 总览
service: jaeger
type: design
env: [all]
version: 2.23.0
status: active
owner: 高晨光
updated: 2026-12-13
---

# jaeger

入口：`https://jaeger.corp.local`　｜　命名空间：`tracing`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 2.23.0 |
| 部署清单 | `manifests/tracing/` |
| 依赖 | PVC `jaeger-badger` 5Gi（Longhorn）、OTel Collector 上报 |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | v2 单体（collector/query/storage 同进程），badger 内嵌无快照 |

## 文档索引

### 安装部署（install/）

- [Jaeger分布式追踪](install/Jaeger分布式追踪.md) — 前面已经把这套环境的指标（Prometheus + Grafana + Thanos）和日志（Loki + OTel Collector）都拉起…

### 回退方案（rollback/）

- [Jaeger-回退](rollback/Jaeger-回退.md) — badger 内嵌存储无快照机制：同版本保留卷、跨版本换空卷；含 LOCK 文件残留的处理

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

