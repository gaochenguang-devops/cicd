---
title: Prometheus 是什么
service: prometheus
type: guide
env: [dev, test, prod]
version: 2.55.1
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/monitoring/
---

# Prometheus 是什么

## 1. 一句话

**指标数据库 + 告警判定器**：每 30 秒去各组件「抓一把数字」（QPS、CPU、内存、错误数），存下来供 Grafana 画图；同时按规则算，命中阈值就推给 Alertmanager。

这套环境里**只有它产生告警**。日志在 ELK，链路在 Jaeger，三者不混。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 指标采集（pull 模式，30s 一次） | 不存长期数据（3 天就滚掉，长期靠 Thanos） |
| 告警规则计算（`rules/*.yaml`） | 不画图（那是 Grafana） |
| 服务发现（K8s SD，自动发现新 Pod） | 不做日志检索（那是 ELK） |
| PromQL 查询 | 不做链路追踪（那是 Jaeger） |

**和 Thanos 的分工**：Prometheus 是「热数据 + 计算」，Thanos 是「冷数据 + 聚合查询」。Grafana 同时挂两个源：近 3 天查 Prometheus，超过 3 天查 Thanos。

## 3. 在你这套环境里长什么样

```
                        ┌─ kubelet / cAdvisor（节点与容器）
                        ├─ kube-state-metrics（对象状态）
   Prometheus 2.55.1 ───┼─ node-exporter（主机 CPU/磁盘/inode）
   （ns monitoring）    ├─ blackbox-exporter（HTTP 探活）
   hostPath 3d 保留     ├─ istiod / istio-proxies（网格）
                        ├─ Jenkins / Harbor / ArgoCD exporter
                        └─ thanos-sidecar（上传对象存储）
        │
        ├── 规则文件 → 命中 → Alertmanager
        └── 查询接口 → Grafana（近 3 天）
```

| 项 | 值 |
|---|---|
| 版本 | `prom/prometheus:v2.55.1` |
| 命名空间 | `monitoring` |
| 入口 | `https://prometheus.corp.local` |
| 存储 | hostPath `/data/monitoring/prometheus`，`retention=3d` |
| 抓取间隔 | 30s（部分 15s） |
| 告警出口 | Alertmanager `alertmanager:9093` |
| 规则来源 | ConfigMap（`prometheus-rules`，改完 reload） |

## 4. 必须知道的 5 个概念

**Target（抓取目标）**：一个 `/metrics` 端点。一个 Target 挂了会有 `TargetDown` 告警——这是最常见的告警，后面专门有排障手册。

**Scrape（抓取）**：一次 HTTP GET `/metrics`。Prometheus 主动拉，不是被推。所以「应用不暴露 `/metrics`」= 永远抓不到。

**Series（时间序列）**：`指标名{标签=值}` 唯一确定一条线。标签基数爆炸（如把 `user_id` 当标签）会拖死 Prometheus。

**Recording Rule**：预计算，把常用 PromQL 结果存成新指标（`job:xxx:rate5m`）。Grafana 里那些 `job:` 开头的指标就是。

**`up` 指标**：Prometheus 自己产生的，`up{job="x"}==0` 表示抓不到。**所有「服务挂了」的排查都从 `up` 开始。**

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Grafana | 主要消费方 |
| Alertmanager | 告警接收方 |
| Thanos | 长期存储（sidecar 上传） |
| kube-state-metrics / node-exporter | 指标来源 |
| Istio | 网格指标（`istio_requests_total`） |
| ELK / Jaeger | 分工：指标 / 日志 / 链路 |
| backup | hostPath 目录 + 规则 ConfigMap |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| Web UI | `https://prometheus.corp.local` |
| 查目标状态 | `/targets`（**排障第一站**） |
| 跑 PromQL | `/graph` |
| 看规则 | `/rules` |
| 看告警 | `/alerts` |
| 配置 | `/config` |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| Grafana 图全是空的 | `/targets` 有没有 DOWN；数据源对不对 |
| `TargetDown` 反复触发 | 见 [`06-runbook/TargetDown排查手册.md`](../06-runbook/TargetDown排查手册.md) |
| 告警不发出 | `/alerts` 有没有 PENDING/FIRING；Alertmanager 配置 |
| 查询报 `too many samples` | PromQL 范围太大 / 标签基数高 |
| 磁盘涨得快 | 保留期 3d 但 series 太多，看 `/tsdb-status` |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么查指标、加抓取目标、reload | [`03-usage/prometheus-使用手册.md`](../03-usage/prometheus-使用手册.md) |
| TargetDown 怎么排 | [`06-runbook/TargetDown排查手册.md`](../06-runbook/TargetDown排查手册.md) |
| 告警规则怎么写 | [`07-config/告警规则体系.md`](../07-config/告警规则体系.md) |
| 长期存储怎么接 | [`../thanos/02-install/Prometheus改造Thanos长期存储.md`](../../thanos/02-install/Prometheus改造Thanos长期存储.md) |
| 整体设计 | [`../design/08-design/一体化可观测平台.md`](../../design/08-design/一体化可观测平台.md) |
