---
title: Grafana 是什么
service: grafana
type: guide
env: [dev, test, prod]
version: 11.3.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/monitoring/
---

# Grafana 是什么

## 1. 一句话

**看板与统一查询界面**：把 Prometheus / Thanos /（历史遗留的 Loki）几路数据画成图，按业务、按集群、按组件分屏展示。

它是你**每天真正盯着看的东西**，其他可观测组件都是它的数据源。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 一屏看完集群、业务、JVM、CI | 不产生指标（那是 exporter） |
| 多数据源统一查询 | 不做告警判定（规则在 Prometheus） |
| 看板版本化（JSON 存 Git） | 不做日志检索（那是 Kibana） |
| 面板级变量/时间对比 | 不做链路追踪（那是 Jaeger） |

## 3. 在你这套环境里长什么样

```
        ┌── Prometheus 2.55.1（近 3 天，主源）
数据源 ─┼── Thanos 0.36.1（全历史）
        └── Loki 3.2.1（0 副本，仅历史配置）
              │
              ▼
        Grafana 11.3.0（ns monitoring）
        ├── 看板：Kubernetes 生产总览 / 业务 RED / JVM / CI 流水线
        └── 入口：grafana.corp.local（gateway Basic Auth → Grafana 登录页）
```

| 项 | 值 |
|---|---|
| 版本 | `grafana/grafana:11.3.0` |
| 命名空间 | `monitoring` |
| 入口 | `https://grafana.corp.local` |
| 管理员 | `admin` / `.env` 的 `GRAFANA_ADMIN_PASS` |
| 存储 | 配置在 ConfigMap/Provisioning，看板 JSON 可入库也可存 Git |
| 默认首页 | `Kubernetes 生产总览` |

**两层认证**：先过 gateway 的 Basic Auth（`monitoring`），再填 Grafana 自己的账号。这是刻意的双保险。

## 4. 必须知道的 4 个概念

**Data Source（数据源）**：Grafana 里配置的查询后端。本环境 3 个。**面板不出数，90% 是数据源的问题**，不是面板的问题。

**Dashboard（看板）**：一组面板的集合，本质是一个 JSON。可以导出、导入、存 Git。

**Panel（面板）**：一张图。类型有 `timeseries`、`stat`、`gauge`、`table`、`bargauge`。**旧版 `singlestat`、`graph` 在 11.x 已废弃**，导入老看板会显示 `Panel plugin not found`。

**Variable（变量）**：看板顶部的下拉框（`$namespace`、`$pod`）。它决定 PromQL 里 `namespace=~"$namespace"` 展开成什么。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Prometheus | 主数据源（近 3 天） |
| Thanos | 历史数据源 |
| Alertmanager | 告警在看板上标注（Annotation） |
| gateway | 入口 + Basic Auth |
| ELK | 分工：图看指标，日志去 Kibana |
| Jaeger | 分工：链路去 Jaeger |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| 首页 | `https://grafana.corp.local` |
| 数据源管理 | `/connections/datasources` |
| 看板列表 | `/dashboards` |
| 告警（Grafana 内置） | `/alerting`（本环境**不用**，告警在 Prometheus） |
| 探索（临时查） | `/explore` |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 面板全空 | 右上角时间范围是不是「Last 5 minutes」；数据源测通没 |
| 只有部分面板空 | 那个面板的 PromQL 指标名变了（如 `singlestat` 废弃） |
| 磁盘/inode 面板空 | `node_filesystem_*` 的 `mountpoint` 标签与查询不匹配 |
| 登录页循环跳 | gateway Basic Auth 与 Grafana 反向代理配置不一致 |
| 看板导入报 `Panel plugin not found` | 老 `graph`/`singlestat` 面板，要换 `timeseries` |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么排查空面板、怎么建看板 | [`03-usage/grafana-使用手册.md`](../03-usage/grafana-使用手册.md) |
| 看板体系怎么设计 | [`08-design/Grafana看板体系.md`](../08-design/Grafana看板体系.md) |
| 指标从哪来 | [`../../40-可观测/prometheus/01-guide/prometheus-说明.md`](../../../40-可观测/prometheus/01-guide/prometheus-说明.md) |
