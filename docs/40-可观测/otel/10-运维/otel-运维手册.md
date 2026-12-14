---
title: OTel Collector 运维手册
service: otel
type: ops
env: [dev, test, prod]
version: contrib 0.160.0
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/monitoring/50-otel-collector.yaml
---

# OTel Collector 运维手册

> 链路的"中转站"：**只做 trace**（日志已归 ELK，指标已归 Prometheus）。以 DaemonSet 跑在每个节点，接收业务 Pod 的 OTLP，转给 Jaeger，同时用两个 connector 把 span 变成指标回灌 Prometheus。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| Collector 的 pipeline（receivers/processors/connectors/exporters） | 业务代码如何埋点（SDK） |
| DaemonSet 部署、资源、队列 | 采样策略（应用侧 `OTEL_TRACES_SAMPLER`） |
| spanmetrics / servicegraph 的产出 | Jaeger 存储（`jaeger/`） |
| sidecar 接入的配置模板 | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | DaemonSet 就绪 | `kubectl -n monitoring get ds otel-collector` | `DESIRED = READY`（每节点 1 个） | 0 ready = 全节点都没起来 |
| 2 | 收了没有 | `curl -s http://otel-collector.monitoring:8889/metrics \| grep otelcol_receiver_accepted_spans` | 数值在增长 | 不增长 = 业务没发或端口不通 |
| 3 | 导出有没有失败 | 同上 grep `otelcol_exporter_send_failed_spans` | 0 或极小 | 增长 = Jaeger 有问题 |
| 4 | 队列积压 | grep `otelcol_exporter_queue_size` | < 容量一半 | 满了会丢 span |
| 5 | connector 产出 | Prometheus 查 `calls_total{job="otel-collector"}` | 有数据 | 无 = spanmetrics 没工作 |
| 6 | 内存 | `kubectl -n monitoring top pod -l app=otel-collector` | 稳定，不持续涨 | 涨 = `memory_limiter` 阈值太低或 span 属性爆炸 |

## 3. Pipeline 结构（改配置前必须看懂）

```
receivers:  otlp（gRPC 4317 / HTTP 4318）
              ↓
processors: memory_limiter → k8sattributes → batch（10s）
              ↓
        ┌─────┴──────┬─────────────┐
   exporters      connectors
   otlp/jaeger    spanmetrics（namespace=traces）
                  servicegraph（ttl 15s）
                        ↓
                  Prometheus（抓 :8889）
```

| 组件 | 作用 | 关键参数 |
| --- | --- | --- |
| `memory_limiter` | 防 OOM，超限拒收 | `limit_percentage` |
| `k8sattributes` | 给 span 补 `k8s.namespace.name` / `pod.name` | 需要 RBAC 读 Pod |
| `batch` | 攒批，减少网络往返 | `timeout: 10s`（**这就是为什么 trace 要等 10 秒才查得到**） |
| `spanmetrics` | 从 span 生成 RED 指标 | `namespace: traces` |
| `servicegraph` | 生成服务调用关系 | `ttl: 15s` |

## 4. 改配置

```bash
# 1) 改 CM
vim manifests/monitoring/50-otel-collector.yaml

# 2) apply
kubectl apply -f manifests/monitoring/50-otel-collector.yaml

# 3) 重启 DaemonSet（Collector 不支持热加载，必须重启）
kubectl -n monitoring rollout restart ds/otel-collector
kubectl -n monitoring rollout status ds/otel-collector --timeout=120s

# 4) 验活
curl -s http://otel-collector.monitoring:8889/metrics | grep -c otelcol_receiver_accepted_spans
```

重启期间 span 会丢（业务 SDK 有重试，但队列有限）。

## 5. 业务如何接入（不侵入代码）

两种方式，详见 `07-配置/OpenTelemetry-Sidecar接入.md`：

| 方式 | 做法 | 适用 |
| --- | --- | --- |
| 环境变量指向 Collector | Pod 加 `OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector.monitoring:4317` | 已有 SDK 的服务 |
| OTel Sidecar | 注入 `opentelemetry-collector` sidecar，由它转发 | 不想改代码、统一出口 |

**无代码侵入的本质**：业务只认一个 OTLP 地址，采样、批处理、路由全部在 Collector/Sidecar 侧完成。

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 本体日志 | `kubectl -n monitoring logs ds/otel-collector --tail=100` |
| 自身指标 | `:8889/metrics`（`otelcol_*`） |
| 看板 | Grafana「OTel 采集」 |
| 告警 | `OTelExporterFailed` 类规则（见 `prometheus/07-配置/`） |

## 7. 容量与水位

| 项 | 当前 | 阈值 |
| --- | --- | --- |
| 副本 | 1（单节点） | DaemonSet 自动跟随节点数 |
| 内存 | 数百 MiB | 持续 > 1GiB 要查属性基数 |
| 队列 | `sending_queue` | 积压 = 下游慢 |
| span 量 | 测试环境很低 | 生产要评估采样率 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 全部 |
| 每周 | 看 `send_failed` 与队列；核对 spanmetrics 指标在出数 |
| 每月 | 备份 CM；复核 `k8sattributes` 的 RBAC |
| 每季 | 评估采样率与资源；升级 Collector（注意 connector 的兼容性） |

## 9. 变更与回退

- 改 pipeline：§4 流程，**改完必须验证"能查到新 trace"**
- 回退：`git revert` CM + 重启
- 兼容性注意：`spanmetrics` 的指标名与 Tempo 的 metrics-generator 保持一致，所以 `otel-service-map` 看板在 Tempo 下线后还能用——改 connector 时别破坏这个约定

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 完全没 trace | `get ds otel-collector` | DaemonSet 没起来 / 业务地址写错 |
| Jaeger 有数据但 Prometheus 没 RED 指标 | `:8889/metrics \| grep calls_total` | spanmetrics 被删或 Prometheus 没抓 8889 |
| 内存持续上涨 | `top pod` | span 属性带高基数字段（如 user_id） |
| 收到但发不出去 | `grep send_failed` | Jaeger 4317 不通 |
| 查 trace 总是慢 10 秒 | — | `batch.timeout=10s`，正常现象 |