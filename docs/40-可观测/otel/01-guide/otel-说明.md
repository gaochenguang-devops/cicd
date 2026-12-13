---
title: OpenTelemetry 是什么
service: otel
type: guide
env: [dev, test, prod]
version: 0.1xx
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/otel/
---

# OpenTelemetry 是什么

## 1. 一句话

**统一的数据采集标准 + 采集器**：应用按 OTel 规范吐出 trace/metric/log，Collector 负责接收、加工、转发给 Jaeger（trace）、Prometheus（metric）、ELK（log）。

它是「**采集层**」。上游是应用，下游是各个存储后端。换后端不用改应用——这是它最大的价值。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 一套 SDK 吐三种信号 | 不做存储（那是 Jaeger/ES/Prometheus） |
| 集中采样、限流、脱敏 | 不做展示 |
| 后端可替换（换 Jaeger 不用改代码） | 不做告警判定 |
| 无代码侵入接入（sidecar 模式） | 不做性能剖析（那是 Pyroscope） |

## 3. 在你这套环境里长什么样

```
应用 Pod（otel-demo / maven-demo）
   │ ① 环境变量指向 localhost:4317
   ▼
OTel Collector Sidecar（同 Pod 注入，或 DaemonSet 加持）
   ├── receivers:  otlp(4317/4318)
   ├── processors: batch / memory_limiter / probabilistic_sampler / k8sattributes
   └── exporters:
        ├── otlp      → jaeger-collector:4317        （trace）
        ├── prometheus→ :8889 被 Prometheus 抓取     （metric）
        └── otlphttp  → logstash / ES                （log）
   ▼
Jaeger 2.23.0 / Prometheus / ELK
```

| 项 | 值 |
|---|---|
| 命名空间 | `otel-sidecar`（Collector）、`otel-demo`（示例应用） |
| 形态 | DaemonSet `otel-collector`（每节点一个） |
| 协议 | OTLP gRPC 4317、OTLP HTTP 4318 |
| 镜像 | 随 jaeger 2.23.0 系列 |
| 配置 | ConfigMap `otel-collector-config` |
| 示例应用 | `api-gateway` / `order-service` / `payment-service` / `redis` |

## 4. 必须知道的 5 个概念

**Signal（信号）**：三类数据——`traces`、`metrics`、`logs`。OTel 用一套 API 管三种。

**Receiver / Processor / Exporter**：Collector 的三段管线。`receiver` 收、`processor` 改、`exporter` 发。

**OTLP**：OTel 的传输协议（gRPC 4317 / HTTP 4318）。**现在只用这个**，Jaeger 的 6831 私有协议在 Jaeger 2.x 已删。

**Resource（资源属性）**：附加在每条数据上的元信息，如 `service.name`、`k8s.pod.name`。**`service.name` 决定 Jaeger 下拉框里的服务名**，不设就是 `unknown_service`。

**Sidecar 注入**：往业务 Pod 里多塞一个 collector 容器，应用只往 `localhost:4317` 发，不关心后端在哪。这就是「无代码侵入」的实现方式。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Jaeger | trace 的下游 |
| Prometheus | metric 的下游（抓 collector 的 `:8889`） |
| ELK | log 的下游 |
| Istio | 网格层也产生 span，走同一个 collector |
| otel-demo | 示例应用，用来验证链路 |
| K8s | `k8sattributes` 处理器补 Pod 元信息 |

## 6. 从哪进去

OTel **没有 UI**（它只是管道）。看数据要去下游：

| 看什么 | 去哪 |
|---|---|
| trace | `https://jaeger.corp.local` |
| metric | `https://grafana.corp.local` |
| log | `https://kibana.corp.local` |
| Collector 自身指标 | `http://<pod>:8888/metrics` |

**健康检查**：

```bash
kubectl -n otel-sidecar get pod -l app=otel-collector
curl -s http://<collector-pod>:13133/     # health_check 扩展
```

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| Jaeger 里没有服务 | Collector 没收到 / exporter 地址错 |
| 服务名是 `unknown_service` | 没设 `OTEL_SERVICE_NAME` / `service.name` |
| 只有 trace 没有 metric | exporter 里没配 prometheus，或没被抓 |
| Collector 内存涨 | `batch` 的 `send_batch_size` 太大 / 没 `memory_limiter` |
| 日志说 `deadline exceeded` | 下游（Jaeger/ES）慢了或挂了 |
| 数据重复 | 既有 sidecar 又有 DaemonSet，同一条被收两次 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么验证接入成功、怎么排错 | [`03-usage/otel-使用手册.md`](../03-usage/otel-使用手册.md) |
| **sidecar 接入的完整配置** | [`07-config/OpenTelemetry-Sidecar接入.md`](../07-config/OpenTelemetry-Sidecar接入.md) |
| 设计原理（为什么无侵入） | [`08-design/OpenTelemetry可观测性.md`](../08-design/OpenTelemetry可观测性.md) |
| 微服务实战（三语言） | [`08-design/OpenTelemetry微服务实战.md`](../08-design/OpenTelemetry微服务实战.md) |
| 三者怎么协同 | [`../design/08-design/一体化可观测平台.md`](../../design/08-design/一体化可观测平台.md) |
