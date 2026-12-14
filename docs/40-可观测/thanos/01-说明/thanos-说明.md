---
title: Thanos 是什么
service: thanos
type: guide
env: [dev, test, prod]
version: 0.36.1
status: active
owner: Morning
updated: 2026-12-13
paths: manifests/monitoring/
---

# Thanos 是什么

## 1. 一句话

**指标长期存储与统一查询层**：Prometheus 只留 3 天，Thanos 把数据块搬到对象存储里长期保留，并提供一个「一个地址查全部历史」的查询入口。

所以 Grafana 里挂两个源：**近 3 天查 Prometheus（快），超过 3 天查 Thanos（全）**。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 突破 Prometheus 3 天保留限制 | 不产生指标（只存和查） |
| 一个查询入口查全部历史 | 不做告警（告警仍在 Prometheus） |
| 跨 Prometheus 实例的去重聚合（为未来扩容留路） | 不做日志（那是 ELK） |
| 降采样（5m/1h 粒度，查一年也快） | 不做写入（只读） |

**「都做数据源是不是浪费」的答案**：不浪费，但**查询职责要分清**。Prometheus 的源用于「近 3 天 + 告警联动」，Thanos 的源用于「历史回溯 + 跨月对比」。如果只挂一个，要么查历史慢，要么近实时缺。

## 3. 在你这套环境里长什么样

```
Prometheus 2.55.1（本地 TSDB 保留 3 天）
  └── thanos-sidecar（同 Pod，grpc 10901 / http 10902）
        │ 每 2h 把压实好的块上传
        ▼
   MinIO 桶 thanos（hostPath /data/thanos/minio，raw 30d / 5m 90d / 1h 永久）
        │                    ▲
        │                    │ 合并 / 降采样 / 按保留策略删除
        ▼                    │
   thanos-store ──────► thanos-compactor（单实例，独占 bucket）
        │ StoreAPI
        ▼
   thanos-query :10902 ──► Grafana 默认数据源（thanos-main）
```

| 项 | 值 |
|---|---|
| 版本 | `thanos:v0.36.1`（Harbor `library/thanos`） |
| 命名空间 | `monitoring` |
| 组件 | **4 个**：`sidecar`（挂 Prometheus）+ `query` + `store` + `compactor` |
| 对象存储 | MinIO（`minio.monitoring:9000`），桶 `thanos`，约 3.85 GB / 28~31 个块 |
| 查询端口 | Query 10902（HTTP，Grafana 与 Grafana 数据源都连这个） |
| 数据源名（Grafana） | `Thanos`，uid `thanos-main`，**是默认数据源**（不是"第二源"） |
| 自监控 | 5 个抓取 job（`thanos-sidecar` / `-query` / `-store` / `-compactor` / `minio`），看板 `thanos-storage` |

**为什么四个组件都要**：单节点也需要 `store`——没有它，Query 只能看到 sidecar 手里的本地块（约 3 天），30 天的历史数据查不到；也需要 `compactor`——没有它，MinIO 里的 2h 小块永远不合并、不降采样、不按保留策略删除，桶会无限涨。

## 4. 必须知道的 4 个概念

**Sidecar**：跟 Prometheus 挤在一个 Pod 里的小容器，负责把 Prometheus 压实出的 2h 块上传到对象存储，同时对外暴露 StoreAPI 让 Query 能读「还没上传的热数据」。

**StoreAPI**：Thanos 组件之间的读接口。Query 通过它向 sidecar / store-gateway 要数据，不直接读文件。

**Dedup（去重）**：多个 Prometheus 采集同一目标时，Query 能按 `replica` 标签去重。单实例场景下没作用，但**标签要先打好**，否则以后扩容要重来。

**Downsampling（降采样）**：把老数据按 5 分钟、1 小时粒度重采样，让 30 天范围的图不用扫原始点。**本环境已启用**：raw 30d / 5m 90d / 1h 永久，由 compactor 执行。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Prometheus | 数据来源（sidecar 挂载） |
| Grafana | 消费方（第二数据源） |
| gateway | 入口 |
| backup | 块目录 + 对象存储桶 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| Query UI（带 PromQL 输入框） | `https://thanos.corp.local` |
| 健康 | `https://thanos.corp.local/-/healthy` |
| Store 列表（看接了哪些源） | `https://thanos.corp.local/stores` |

**`/stores` 是排障第一站**：如果 sidecar 没连上，这里只显示自己，查询就查不到数据。

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 查不到历史数据 | `blocks_loaded` 是不是 0（store 挂了/连不上 MinIO） |
| 查 3 天内的数据也空 | Query 的 `--store` 参数没指向 sidecar |
| 7 天前空、1 天前正常 | 看 bucket 里有没有那天的块——**很可能是从未上传过，不是丢了** |
| Grafana 的 Thanos 源报错 | 数据源 URL 写成 `https://` 但 Query 是 http |
| 和 Prometheus 结果不一致 | 一个是 `rate[5m]`、一个是降采样后的 5m 点，正常误差 |
| 磁盘一直涨 | compactor 停了或熔断（`thanos_compact_halted=1`），旧块没删 |
| 看板 `thanos-storage` 某节全空 | 先确认 5 个 job 的 `up`：`up{job=~"thanos-.*\|minio"}` |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么查历史、怎么看 store 状态 | [`03-使用/thanos-使用手册.md`](../03-使用/thanos-使用手册.md) |
| 怎么把 Prometheus 改成带 sidecar | [`02-安装/Prometheus改造Thanos长期存储.md`](../02-安装/Prometheus改造Thanos长期存储.md) |
| 回退到纯 Prometheus | [`05-回退/Thanos-回退.md`](../05-回退/Thanos-回退.md) |
| 为什么两个数据源不浪费 | [`../design/08-设计/一体化可观测平台.md`](../../design/08-设计/一体化可观测平台.md) |
