---
title: Jaeger 运维手册
service: jaeger
type: ops
env: [dev, test, prod]
version: v2.23.0
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/tracing/
---

# Jaeger 运维手册

> 全站**唯一的链路后端**（OTel Collector → OTLP → Jaeger v2 → badger 本地存储）。注意它不在 Grafana 里，看 trace 直接开 `https://jaeger.corp.local`。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| Jaeger v2 本体、badger 存储、保留期 | span 的内容与采样策略（应用侧 + OTel） |
| 两个 Service（收数口 / 查询口） | 指标（Prometheus） |
| UI 可用性 | 日志（ELK） |
| 存储卷（Longhorn 5Gi） | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n tracing get pod` | `jaeger-*` 1/1 | 挂 = 链路全丢（OTel 会重试后丢弃） |
| 2 | UI 可达 | `curl -s -o /dev/null -w '%{http_code}' https://jaeger.corp.local/` | 200 | 502 = Pod 没起 |
| 3 | 查询口 | `kubectl -n tracing get svc jaeger-ui -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}'` | `10.109.188.82:16686` | 端口不是 16686 说明 Service 改了 |
| 4 | 能查到 trace | `curl -s 'http://<jaeger-ui>/api/traces/<最近一个trace_id>'` | 有 `"traceID"` | 空 = 存储没写进去 |
| 5 | 存储水位 | `kubectl -n tracing exec <pod> -- df -h /badger` | < 80%（5Gi 卷） | 满了会拒绝写入 |
| 6 | OTel 出口 | `kubectl -n monitoring logs ds/otel-collector --tail=50 \| grep -i 'export'` | 无 `failed` | 导出失败 = Jaeger 收不了 |

## 3. 两个 Service 别搞混（最容易踩的坑）

| Service | 端口 | 用途 |
| --- | --- | --- |
| `jaeger` | **4317** | OTLP gRPC 收数口，给 OTel Collector 用 |
| `jaeger-ui` | **16686** | HTTP 查询口 + UI，给人用 |

**坑**：用 `kubectl get svc jaeger -o jsonpath='{.spec.ports[0].port}'` 拿到的是 4317，拿去 `curl /api/traces/xxx` 会**空返回而不是报错**，看起来像"查不到 trace"。

正确写法：

```bash
J=$(kubectl -n tracing get svc jaeger-ui -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}')
curl -s "http://$J/api/traces/<trace_id>" | head -c 300
```

## 4. 存储（badger，单机文件）

| 项 | 现状 | 说明 |
| --- | --- | --- |
| 类型 | badger（本地 LSM） | 不是分布式，单节点 |
| 位置 | `/badger`（PVC 5Gi，Longhorn） | 单节点下卷是 `degraded`（副本无处分配） |
| 保留 | badger 的 TTL | 未显式配置时按默认，注意卷会满 |
| 写入方式 | 批量（OTel batch 10 秒） | 刚发起的 trace 立刻查**必然查不到** |

调整保留（改 `jaeger-config`，重启生效）：

```yaml
# 例：span 保留 72 小时
storage:
  badger:
    ephemeral: false
    directory: /badger
    ttl:
      spans: 72h
```

## 5. 查 trace 的三种方式

```bash
# 1) 按 trace_id（最准）
curl -s "http://<jaeger-ui>/api/traces/<id>"

# 2) UI 搜索：Service + Operation + Tag 过滤
#    https://jaeger.corp.local → Search → Service: api-gateway

# 3) 从业务日志里拿 trace_id（推荐，最贴近排障）
#    Kibana 搜 "trace_id" → 复制 ID → 回 Jaeger 查
```

> `/api/services` 在 jaeger-ui 上可能返回 `404 page not found`（v2 的 API 路径变化），这不影响 `/api/traces/<id>`。别拿它当健康检查。

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 本体日志 | `kubectl -n tracing logs <pod> --tail=100` |
| 采集情况 | UI → System Architecture / Monitor 页 |
| 自身指标 | Jaeger v2 暴露 `/metrics`（`jaeger_*`） |
| 上游 | OTel Collector 的 `otelcol_exporter_send_failed_spans` |

## 7. 容量与水位

| 项 | 当前 | 阈值 |
| --- | --- | --- |
| badger 卷 | 5Gi | 80% 必须调 TTL 或扩卷 |
| 每日 span 量 | 数百~数千（测试环境） | — |
| 查询延迟 | < 1s | 变慢说明卷快满了 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 4 项 |
| 每周 | 看卷增长；抽查 trace 能否查到 |
| 每月 | 备份配置（`jaeger-config` CM）；评估 TTL 是否合适 |
| 每季 | 演练"清空 badger 后重建"（确认清空是安全操作） |

## 9. 变更与回退

- 改配置：改 `manifests/tracing/` 下 CM → `rollout restart`（重启期间 trace 会丢，OTel 缓冲有限）
- 回退：见 `05-回退/Jaeger-回退.md`
- **彻底重置**：删 PVC 重建（历史 trace 全丢，只在测试环境可接受）

## 10. Monitor 页面与调用关系图（SPM，2026-12-14 打通）

Jaeger 的两个"看数据"页面走的是**两条完全不同的查询**，别混为一谈：

| 页面 | 查什么 | 数据在哪个组件 | 空了先看 |
| --- | --- | --- | --- |
| System Architecture（调用关系图） | `/api/dependencies` | Prometheus 的 `traces_service_graph_request_total`（servicegraph connector） | 有没有流量 |
| Monitor（QPS / 错误率 / P95） | `/api/metrics/calls|errors|latencies` | Prometheus 的 `traces_span_metrics_*`（**recording rule 造的别名**） | 别名有没有产出 |

**两者都不碰 badger**——trace 存储只管"按 ID 查单条链路"。

### 10.1 调用关系图：只差流量

```bash
# 序列在不在（为 0 = 近期无流量，序列被 Prometheus 判 stale 删了）
curl -s --get --data-urlencode 'query=count(traces_service_graph_request_total)' http://10.98.134.245:9090/api/v1/query
# 打一轮真实业务请求
GW=$(kubectl -n otel-demo get svc api-gateway -o jsonpath='{.spec.clusterIP}')
curl -s -X POST "http://$GW:8080/api/checkout" -H 'Content-Type: application/json' \
  -d '{"user_id":"U1","sku":"SKU-A100","quantity":1,"price":499}' >/dev/null
# 90 秒后看图
curl -s "http://$(kubectl -n tracing get svc jaeger-ui -o jsonpath='{.spec.clusterIP}'):16686/api/dependencies?endTs=$(date +%s000)&lookback=3600000"
```

本环境由 `otel-demo/traffic-gen` 每 30 秒打一轮保证不断（见 `manifests/tracing/30-traffic-gen.yaml`）。
**实测边**：`api-gateway→order-service`、`order-service→payment-service`、`order-service→redis`。
`user` 这类 `connection_type=virtual_node` 的虚拟节点会被 Jaeger 过滤掉，不显示是正常的。

### 10.2 Monitor 页面：指标名对不上，靠 recording rule 补别名

Jaeger v2.23 内部**硬编码**了旧版指标名，从它发出的原始请求体抓到的是：

```promql
sum(rate(traces_span_metrics_calls{service_name =~ "x", span_kind =~ "SPAN_KIND_SERVER"}[10m])) by (service_name)

histogram_quantile(0.95, sum(rate(traces_span_metrics_duration_milliseconds_bucket{...}[10m])) by (service_name,le))

sum(rate(traces_span_metrics_calls{service_name =~ "x", status_code = "STATUS_CODE_ERROR"}[10m]))
  / sum(rate(traces_span_metrics_calls{service_name =~ "x"}[10m]))
```

而本环境 OTel spanmetrics connector 产出的是 `traces_calls_total` / `traces_duration_milliseconds_*`。
名字差一点点，结果就是**接口 200 但 `metrics:[]`**，页面一片空白。

修法是在 `manifests/monitoring/31-corp-rules.yaml` 里加一组 recording rule（`jaeger-spm-alias`）：

| 别名（Jaeger 要的） | 实际指标 |
| --- | --- |
| `traces_span_metrics_calls` | `traces_calls_total` |
| `traces_span_metrics_duration_milliseconds_bucket` | `traces_duration_milliseconds_bucket` |
| `traces_span_metrics_duration_milliseconds_sum` | `traces_duration_milliseconds_sum` |
| `traces_span_metrics_duration_milliseconds_count` | `traces_duration_milliseconds_count` |

> 改完执行 `kubectl apply -f 31-corp-rules.yaml && kubectl -n monitoring rollout restart deploy/prometheus`，
> **要等满 10 分钟**（Jaeger 用 `rate(...[10m])`，别名序列不足 10 分钟数据时算不出值，
> 期间页面仍然是空的，别以为没修好）。

### 10.3 手动调接口的两个单位坑

| 参数 | 正确单位 | 错了会怎样 |
| --- | --- | --- |
| `start` / `end` | **秒**（可带小数） | 传毫秒 → 时间跑到公元 5 万年 |
| `step` | **毫秒** | 传 60 → 折成 0.06 秒 → `400 exceeded maximum resolution of 11,000 points` |
| `spanKind` | `server` / `client` / `internal`（小写） | 传 `SPAN_KIND_SERVER` → `400 unsupported span kind` |

Jaeger UI 自己传的是 `step=60000`，所以页面本身不受这个坑影响——**只有手写 curl 会踩**。

```bash
J=$(kubectl -n tracing get svc jaeger-ui -o jsonpath='{.spec.clusterIP}')
E=$(date +%s); S=$(( E - 3600 ))
curl -s "http://$J:16686/api/metrics/calls?service=api-gateway&spanKind=server&start=$S&end=$E&step=60000&ratePerMinute=true"
# 期望：{"name":"service_call_rate", ..., "metrics":[{"labels":[{"name":"service_name","value":"api-gateway"}], "values":[[..., "0.02"]]}]}
```

### 10.4 Monitor 页面实测值（2026-12-14 修复后）

| 指标 | 响应字段 | 实测 |
| --- | --- | --- |
| `calls` / api-gateway / server | `service_call_rate` | 0.026 → 0.068 /s（30 秒一轮流量，波峰波谷正常） |
| `latencies` P95 / api-gateway / server | `service_latencies` | 190 ms |
| `errors` / api-gateway / server | `service_error_rate` | 0（无 `STATUS_CODE_ERROR`） |

返回结构（注意值在 `metricPoints[].gaugeValue.doubleValue`，不是 `values[]`）：

```json
{"name":"service_call_rate","type":"GAUGE",
 "metrics":[{"labels":[{"name":"service_name","value":"api-gateway"}],
             "metricPoints":[{"gaugeValue":{"doubleValue":0.068},"timestamp":"2026-12-14T12:03:32.188Z"}]}]}
```

> 用 curl + python 解析时踩过坑：字段是 `metricPoints[].gaugeValue.doubleValue`，
> 不是 Jaeger v1 老版本的 `values[]`，读错会误判成"页面没数据"。

## 11. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| UI 打不开 | `kubectl -n tracing get pod` | Pod 挂了 / 网关后端 IP 变 |
| 查 trace 一直 404 | 确认 trace_id 是否正确、是否等了 10 秒 | batch 未落库 / 采样丢弃 |
| 所有 trace 都没了 | `df -h /badger` | 卷满，写入被拒 |
| Jaeger 有数据但 Grafana 没有 | — | **正常**，链路不进 Grafana |
| OTel 报导出失败 | `logs ds/otel-collector \| grep failed` | Jaeger 挂 / 4317 端口不对 |
| 调用关系图空 | `count(traces_service_graph_request_total)` | 没流量，序列被 stale 删了 → 见 §10.1 |
| Monitor 页空但 trace 能查 | `count(traces_span_metrics_calls)` | 别名没建或不足 10 分钟 → 见 §10.2 |
| 手动调 `/api/metrics/*` 报 11000 points | — | step 传成秒了，要用毫秒 → 见 §10.3 |