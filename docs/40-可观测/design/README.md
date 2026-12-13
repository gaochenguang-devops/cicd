---
title: 可观测域设计总览 总览
service: observability
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# 可观测域设计总览

入口：`—（方案类）`　｜　命名空间：`—`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 方案类，无独立组件 |
| 部署清单 | `manifests/monitoring/`、`manifests/elk/`、`manifests/tracing/` |
| 依赖 | — |
| 备份覆盖 | 见 `10-平台基础/backup/08-design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 定义「指标 Prometheus+Thanos / 日志 ELK / 链路 OTel+Jaeger」三栈分工 |

## 文档索引

### 说明（01-guide/）

- [可观测性-说明](01-guide/可观测性-说明.md) — 三支柱分工、保留期取舍、为什么日志只留 ELK

### 使用（03-usage/）

- [可观测性-使用手册](03-usage/可观测性-使用手册.md) — 四套剧本：收到告警 / 接口慢 / 接口错 / 三处对不上

### 设计文档（08-design/）

- [可观测性](08-design/可观测性.md) — 对外入口（均经网关 192.168.200.210）：
- [可观测性现状评估与优化](08-design/可观测性现状评估与优化.md) — 证据：grafana-datasource 只有 prom-main（http://prometheus...:9090）、loki-main、…
- [一体化可观测平台](08-design/一体化可观测平台.md) — ┌──────────────── 采集层 ────────────────┐

### 关联与对接（09-interop/）

- [可观测性-对接](09-interop/可观测性-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

## 缺口

- 无 `02-install/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `rollback/`：出问题没有回退路径
- 无 `runbook/`：日常操作和排障没有依据

