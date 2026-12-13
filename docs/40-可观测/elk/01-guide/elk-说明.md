---
title: ELK 是什么
service: elk
type: guide
env: [dev, test, prod]
version: 8.15.3
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/elk/
---

# ELK 是什么

## 1. 一句话

**日志的收集、存储、查询平台**：Filebeat 从每个节点的容器里捞日志，Logstash 清洗，Elasticsearch 存，Kibana 给你一个能按条件搜的界面。

这套环境里**日志只有这一套**。指标在 Prometheus，链路在 Jaeger，三者不交叉。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 全集群容器日志集中收集 | 不做指标（那是 Prometheus） |
| 按服务/时间/关键字秒级检索 | 不做链路追踪（那是 Jaeger） |
| 日志聚合统计（如「5xx 一天多少条」） | 不做长期冷存（10Gi 卷，靠 ILM 滚动） |
| 结构化解析（把 JSON 日志拆成字段） | 不做告警主通道（日志告警辅助） |

## 3. 在你这套环境里长什么样

```
每个节点 /var/log/pods/**   （containerd 写的容器 stdout）
   │
   ▼ Filebeat（DaemonSet，每节点一个）
   │ 自动加字段：namespace / pod / container / node
   ▼ Logstash（Deployment）
   │ grok 解析 + 丢字段 + 打标签
   ▼ Elasticsearch 8.15.3（StatefulSet，10Gi longhorn）
   │ 索引：logs-app-YYYY.MM.dd
   ▼ Kibana 8.15.3
   └── 入口：kibana.corp.local（经 gateway）
```

| 组件 | 版本 | 形态 | 作用 |
|---|---|---|---|
| Filebeat | 8.15.3 | DaemonSet | 采集容器日志 |
| Logstash | 8.15.3 | Deployment | 解析/清洗 |
| Elasticsearch | 8.15.3 | StatefulSet 1 副本 | 存储 + 检索 |
| Kibana | 8.15.3 | Deployment | 查询界面 |
| 存储 | — | PVC `data-elasticsearch-0` 10Gi（longhorn） | |

**四个版本必须齐平**：8.15.3 全套。混版本会出现「Filebeat 发的模板 ES 不认」这类问题。

## 4. 必须知道的 5 个概念

**Index（索引）**：ES 里的一类数据集合，按天切（`logs-app-2026.12.13`）。查询时要选索引模式。

**Index Pattern（索引模式）**：Kibana 里配的 `logs-*`，告诉它「查哪些索引」。

**Document（文档）**：一条日志。字段有 `@timestamp`、`message`、`kubernetes.namespace`、`log.level` 等。

**ILM（Index Lifecycle Management）**：索引的自动生命周期（hot → warm → delete）。10Gi 的卷必须靠它滚动删除，否则几天就满。

**Grok**：Logstash 的正则方言，把 `message` 拆成字段。写错一个字符就整条不解析（会落到 `_grokparsefailure` 标签）。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| gateway | 入口（`kibana.corp.local` → Kibana） |
| Prometheus | 分工：日志 vs 指标 |
| Jaeger | 分工：日志 vs 链路 |
| es-alerts | 从 ES 里查异常日志转成告警 |
| K8s | `/var/log/pods` 的来源 |
| backup | ES 快照 + ILM 配置 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| Kibana 首页 | `https://kibana.corp.local` |
| Discover（查日志） | `/app/discover` |
| 索引管理 | `/app/management/data/index_management` |
| Dev Tools（直接跑 DSL） | `/app/dev_tools` |
| 健康 | `https://kibana.corp.local/api/status` |

**账号**：Kibana 走 gateway Basic Auth（`monitoring`），ES 内置用户 `elastic`（`.env` 的 `ELASTIC_PASSWORD`）。

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| Kibana 能开但搜不到日志 | 索引模式的时间字段不对 / 没数据 |
| 「今天最新日志」停在几小时前 | Filebeat 挂了 / ES 写满只读 |
| ES 变红（red） | 分片未分配，看 `_cluster/health` |
| 磁盘满导致拒写 | `index.blocks.read_only_allow_delete`，需清索引 |
| 日志字段解析不出来 | Logstash 的 grok 失败，看 `_grokparsefailure` |
| Kibana 502 | Kibana Pod 没起，或连不上 ES |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么搜日志、怎么看图表 | [`03-usage/elk-使用手册.md`](../03-usage/elk-使用手册.md) |
| **配置详解**（Filebeat/Logstash/ES/Kibana 每项什么作用） | [`06-runbook/ELK使用手册.md`](../06-runbook/ELK使用手册.md) |
| 从零部署 | [`02-install/ELK日志平台K8s部署与使用.md`](../02-install/ELK日志平台K8s部署与使用.md) |
| 升级（四件必须齐平） | [`04-upgrade/ELK-8.15.x升级.md`](../04-upgrade/ELK-8.15.x升级.md) |
| 回退 | [`05-rollback/ELK-回退.md`](../05-rollback/ELK-回退.md) |
