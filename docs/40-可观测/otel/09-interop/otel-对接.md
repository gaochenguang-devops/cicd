---
title: otel 对接
service: otel
type: interop
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/otel/
---

# otel 对接

## 1 我在链路里的位置

**L5 的链路采集层，无代码侵入的那一段。** 业务只按标准打 OTLP，剩下的我转。

```
业务 Pod（Java/Go/Node）
   │ sidecar: otel-collector（监听 localhost:4317）
   │ 或 DaemonSet collector（监听节点 4317）
   ▼
otel-collector（processors: memory_limiter → batch）
   ├──► jaeger:4317（trace）
   ├──► prometheus 抓 8888（自身指标）
   └──► 8890（span metrics，供 RED 看板）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 上游 | 业务 Pod | OTLP gRPC 4317 / HTTP 4318 | 无代码侵入靠 sidecar 注入 |
| 下游 | jaeger | OTLP 4317 | trace 落点 |
| 下游 | prometheus | 8888（collector 自身）/ 8890（span metrics） | job `otel-collector`、`otel-spanmetrics` |
| 入口 | 无 | — | 不对外暴露 |

## 3 两种接入方式（**二选一，别同时**）

| 方式 | 怎么工作 | 优点 | 代价 |
|---|---|---|---|
| **Sidecar**（当前主用） | 每个业务 Pod 注入一个 collector，业务发 localhost:4317 | 完全无侵入、隔离好、按 Pod 限流 | 每 Pod 多 ~50Mi 内存 |
| DaemonSet | 每节点一个 collector，业务发节点 IP:4317 | 资源省 | 需要业务侧改 endpoint（有侵入） |

**同时开 = 同一 span 采两次**，Jaeger 里同一 trace 的 span 数量翻倍，延迟统计直接错。

## 4 关键配置

```yaml
# collector 的 processors 顺序是硬要求
processors:
  memory_limiter:            # 必须第一位：先限内存，再处理
    check_interval: 1s
    limit_mib: 400
  batch: {}                  # 批量发送，减少 jaeger 压力
```

```yaml
# 业务侧只需要四个环境变量（无代码改动的关键）
env:
  - name: OTEL_SERVICE_NAME            # 不设就是 unknown_service
    value: order-service
  - name: OTEL_EXPORTER_OTLP_ENDPOINT
    value: http://localhost:4317
  - name: OTEL_EXPORTER_OTLP_PROTOCOL
    value: grpc
  - name: OTEL_RESOURCE_ATTRIBUTES
    value: deployment.environment=test
```

## 5 自检

```bash
# ① sidecar 真的注入进去了
kubectl -n otel-demo get pod -o jsonpath='{range .items[*]}{.metadata.name}{" "}{range .spec.containers[*]}{.name}{","}{end}{"\n"}{end}'
# 看到什么算成功：每行含 otel-collector

# ② collector 在收（没有导出失败）
kubectl -n otel-sidecar logs ds/otel-collector --tail=30 | grep -iE 'error|failed'
# 看到什么算成功：无 "exporting failed"

# ③ collector 自身指标
kubectl -n otel-sidecar exec ds/otel-collector -- wget -qO- localhost:8888/metrics | grep -c '^otelcol_'
# 看到什么算成功：数字 > 0

# ④ jaeger 收到了
curl -s http://jaeger.tracing:16686/api/services | head -c 200
# 看到什么算成功：{"data":["order-service",...]}，含你的服务名

# ⑤ span metrics 在 Prometheus 里
kubectl -n monitoring exec deploy/prometheus -- \
  wget -qO- 'http://localhost:9090/api/v1/query?query=calls_total' | head -c 120
# 看到什么算成功：result 非空
```

## 6 相关

- [otel 说明](../01-guide/otel-说明.md)
- [OpenTelemetry Sidecar 接入](../07-config/OpenTelemetry-Sidecar接入.md)
- [OpenTelemetry 微服务实战](../08-design/OpenTelemetry微服务实战.md)
- [日志与链路对接](../../../70-关联与对接/interop/07-config/日志与链路对接.md)
- [jaeger 对接](../../jaeger/09-interop/jaeger-对接.md)
