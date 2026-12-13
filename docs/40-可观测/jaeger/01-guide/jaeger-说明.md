---
title: Jaeger 是什么
service: jaeger
type: guide
env: [dev, test, prod]
version: 2.23.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/tracing/
---

# Jaeger 是什么

## 1. 一句话

**链路追踪的存储与查看界面**：一个请求从 `api-gateway` 进、经过 `order-service`、`payment-service`、`redis`，每一跳耗时多少、哪一跳报错，在这一个页面里能一次看完。

指标告诉你「慢了」，日志告诉你「报错了」，**只有链路告诉你「慢在哪一跳、错在哪一跳」**。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 一次请求的完整调用链 | 不做指标聚合（那是 Prometheus） |
| 每一跳的耗时与状态码 | 不做日志全文检索（那是 ELK） |
| 错误 span 的精确定位（含异常栈） | 不做采样策略决策（那是 Collector） |
| 服务依赖拓扑图 | 不做告警（告警在 Prometheus） |

**边界**：Jaeger 是**只读展示端**。数据的产生在应用（OTel SDK）和汇聚在（OTel Collector），Jaeger 只负责存 + 查。

## 3. 在你这套环境里长什么样

```
应用（otel-demo / maven-demo）
   │ OTLP gRPC 4317
   ▼
OTel Collector（ns otel-sidecar，DaemonSet）
   │ OTLP
   ▼
Jaeger 2.23.0（ns tracing）
   ├── collector（收）
   ├── query（查 + UI）
   └── badger 存储（PVC jaeger-badger 5Gi，longhorn）
   ▼
jaeger.corp.local
```

| 项 | 值 |
|---|---|
| 版本 | `jaegertracing/jaeger:2.23.0` |
| 命名空间 | `tracing` |
| 入口 | `https://jaeger.corp.local` |
| 存储 | badger（本地 KV），PVC 5Gi |
| 接收端口 | 4317（OTLP gRPC）/ 16686（UI） |
| 采样 | 由 Collector 决定（当前全采或 10%） |
| 保留 | 受 5Gi 限制，实测约 3~7 天 |

**注意 Jaeger 2.x 的变化**：2.x 是 OTel-native 版本，**移除了 Jaeger 私有协议（6831/14268）**，只收 OTLP。老代码用 `jaeger-client` 的接不上，必须换 OTel SDK。

## 4. 必须知道的 5 个概念

**Trace（链路）**：一次完整请求，有一个 `traceID`，由多个 Span 组成。

**Span（跨度）**：一个操作单元。字段：`spanID`、`operationName`、`startTime`、`duration`、`status`、`tags`、`logs`。

**Parent-Child**：Span 之间的父子关系决定调用树。`api-gateway` 是根，它调 `order-service` 是子，`order-service` 调 `redis` 是孙。

**TraceID 传播**：跨进程靠 HTTP header `traceparent`（W3C 标准）。**这是无代码侵入的关键**——只要框架/网格透传 header，不用改业务代码。

**Sampling（采样）**：100% 采样很贵。当前配置决定「多少请求进去」。采样率太低会出现「明明有请求但查不到 trace」。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| OTel Collector | 唯一数据来源 |
| Istio | 网格层生成 span（`istio-ingressgateway` → app） |
| gateway | 入口（`jaeger.corp.local`） |
| Prometheus | 分工：指标 vs 链路 |
| ELK | 分工：日志 vs 链路（用 traceID 关联） |
| backup | badger 目录 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| 搜 trace | `https://jaeger.corp.local/search` |
| 服务列表 | 首页左上 `Service` 下拉 |
| 依赖拓扑 | `/dependencies` |
| 系统信息 | `/api/services` 返回所有服务名 |

**打不开时的自查**（本环境遇到过 `ERR_INVALID_RESPONSE`）：

```bash
curl -sk -o /dev/null -w '%{http_code}\n' https://jaeger.corp.local/
kubectl -n tracing get pod
kubectl -n gateway exec deploy/gateway -- nginx -t
```

`ERR_INVALID_RESPONSE` 是**浏览器收到了不是 HTTP 的响应**——通常是 gateway 里这个 server 块的 `proxy_pass` 指向了 https 上游但没配 `proxy_ssl_server_name`，或后端直接断连。见使用手册任务 F。

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 页面打不开 `ERR_INVALID_RESPONSE` | gateway 的 server 块配置（不是 Jaeger 本身） |
| 能开但搜不到任何 trace | Collector 没把数据送过来 / 采样率 0 |
| 只有部分服务有 trace | 那个服务没注入 SDK 或没传播 header |
| trace 断成几段 | header 在某跳丢了（常见于异步/消息队列） |
| 存储满后不写了 | badger 5Gi 满，需扩卷或降采样 |
| 查询很慢 | badger 单机 + 数据多，属正常，缩时间范围 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么搜 trace、怎么读懂一棵调用树 | [`03-usage/jaeger-使用手册.md`](../03-usage/jaeger-使用手册.md) |
| 部署过程 | [`02-install/Jaeger分布式追踪.md`](../02-install/Jaeger分布式追踪.md) |
| 数据怎么来的（sidecar 接入） | [`../otel/07-config/OpenTelemetry-Sidecar接入.md`](../../otel/07-config/OpenTelemetry-Sidecar接入.md) |
| 回退 | [`05-rollback/Jaeger-回退.md`](../05-rollback/Jaeger-回退.md) |
| 三者怎么配合 | [`../design/08-design/一体化可观测平台.md`](../../design/08-design/一体化可观测平台.md) |
