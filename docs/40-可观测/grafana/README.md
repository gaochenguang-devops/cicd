---
title: grafana 总览
service: grafana
type: design
env: [all]
version: 11.3.0
status: active
owner: 高晨光
updated: 2026-12-13
---

# grafana

入口：`https://grafana.corp.local`　｜　命名空间：`monitoring`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 11.3.0 |
| 部署清单 | `manifests/monitoring/` |
| 依赖 | Prometheus、Thanos（主数据源）；Loki/Tempo 已停用（0 副本） |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 看板以 Prometheus/Thanos 为源，日志与链路分别去 Kibana 和 Jaeger 查 |

## 文档索引

### 设计文档（design/）

- [Grafana看板体系](design/Grafana看板体系.md) — 整理前的真实状态：8 个看板，其中 1 个（kube-state-metrics-v2）有 30 个面板在 Grafana 11 里直接报 "P…

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径
- 无 `runbook/`：日常操作和排障没有依据

