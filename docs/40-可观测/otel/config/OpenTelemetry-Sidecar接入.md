---
title: OpenTelemetry Collector Sidecar 接入（otel-demo）
service: otel
type: config
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-13
---

# OpenTelemetry Collector Sidecar 接入（otel-demo）

> 本文记录把 `otel-demo` 三个服务（api-gateway / order-service / payment-service）从「应用直连 DaemonSet Collector」改成「每 Pod 一个 OTel Collector sidecar」的完整做法、实测数据和踩坑。
> 所有数字都是 2026-12-13 在本集群（`pxe-boot-test-1`，K8s v1.32.13）实测，不是估算。

## 1. 为什么要改成 sidecar

改造前的链路是：

```
业务 Pod → 集群DNS → monitoring/otel-collector（DaemonSet，hostNetwork:4317）→ Jaeger + Tempo
```

能跑，但有三个硬伤：

| 问题 | 说明 |
|---|---|
| 跨节点依赖 | DaemonSet 用 `hostNetwork`，业务只能走 `节点IP:4317` 或 Service；任一节点 Collector 挂掉，该节点所有业务的 trace 一起断 |
| 配置一刀切 | 全集群共用一个 ConfigMap，想给某个服务单独做采样/过滤/加属性，只能改全局 |
| 故障域大 | Collector 重启期间所有服务都在重试队列里打转，业务侧看到的是 exporter 报错 |

sidecar 模式把「采集」下沉到 Pod 内部：

```
业务容器 → 127.0.0.1:4317（同 Pod 的 sidecar）→ Jaeger / Tempo
```

好处是采集与业务同生命周期、按服务独立配置、不经过节点网络。代价是每 Pod 多一个容器（本环境实测 requests 20m CPU / 64Mi，limits 300m / 256Mi）。

**重要边界**：sidecar 只接管 **traces**。指标仍由 DaemonSet Collector 暴露 `:8889` 给 Prometheus 主动抓，日志仍由 DaemonSet 的 `filelog` 采集。也就是说改造后两套并存，各管一段，不是完全替换。

## 2. 改造前必须知道：otel-demo 里原本的「第二个容器」不是 OTel

很多人会看错：

```bash
kubectl -n otel-demo get pod -l app=api-gateway -o jsonpath='{.items[0].spec.containers[*].name}'
# 改造前输出：api-gateway istio-proxy
```

那个 `istio-proxy` 是 **Istio 服务网格的数据面**，和 OpenTelemetry 无关。另外本集群 `meshConfig` 里**没有**配 `defaultProviders.tracing`，所以 istio-proxy 只产指标、不产 span。改造后的容器顺序是：

```
api-gateway  otel-collector  istio-proxy
```

## 3. 三份落地物

| 文件 | 作用 |
|---|---|
| `manifests/otel-sidecar/00-configmap.yaml` | sidecar 专用 Collector 配置（ns `otel-demo`，名 `otel-sidecar-config`） |
| `scripts/otel-sidecar/01-mirror-collector-image.sh` | 把 `otel/opentelemetry-collector-contrib:0.160.0` 转存到 Harbor（`library` 项目必须用 admin 推，robot 账号无权限） |
| `scripts/otel-sidecar/02-inject-sidecar.py` | 幂等注入脚本：加 volume、加 `otel-collector` 容器、改应用侧 endpoint |

### 3.1 sidecar 配置要点（`00-configmap.yaml`）

```yaml
receivers:
  otlp:
    protocols:
      grpc: { endpoint: 127.0.0.1:4317 }   # 只听本机，Pod 外访问不到
      http: { endpoint: 127.0.0.1:4318 }
processors:
  memory_limiter: { check_interval: 1s, limit_mib: 128, spike_limit_mib: 32 }
  batch:          { send_batch_size: 512, timeout: 2s }
exporters:
  otlp/jaeger:  { endpoint: jaeger.tracing.svc.cluster.local:4317,  tls: { insecure: true } }
  otlp/tempo:   { endpoint: tempo.monitoring.svc.cluster.local:4317, tls: { insecure: true } }
service:
  telemetry:
    metrics: { level: normal, address: 127.0.0.1:8888 }   # 排障用，见第 5 节
```

三个刻意的选择：

- **`127.0.0.1` 而不是 `0.0.0.0`**：sidecar 不需要被 Pod 外访问，绑本机等于天然做了访问控制。
- **不加 `k8sattributes`**：Pod 默认 ServiceAccount 没有 `list pods` 权限，加了会在启动时报 forbidden 并丢数据。要 k8s 元数据就得先补 RBAC。
- **`telemetry.metrics` 打开 `:8888`**：这是后面验证「span 到底走没走 sidecar」的唯一可靠通道。

### 3.2 注入脚本做的事（`02-inject-sidecar.py`）

对每个 Deployment 做四步，重复执行结果一致：

1. 加 volume `otel-sidecar-config`（来自 ConfigMap，挂 `/etc/otel-sidecar`）
2. 加容器 `otel-collector`（镜像走 Harbor，`--config=/etc/otel-sidecar/config.yaml`，`runAsUser: 10001`，`drop: ALL`）
3. 改应用容器的 `OTEL_EXPORTER_OTLP_ENDPOINT` 指向 `127.0.0.1:4317`
4. `kubectl apply -f -` 并等 rollout

## 4. 踩坑一：Go 服务的 OTLP endpoint 不能乱写

改造时把 api-gateway 的 endpoint 写成 `127.0.0.1:4317`，应用日志里出现：

```
"msg"="parse url" "error"="parse \"127.0.0.1:4317\": first path segment in URL cannot contain colon"
```

改成 `http://127.0.0.1:4317` 后变成另一条：

```
traces export: failed to exit idle mode: invalid target address http://127.0.0.1:4317,
error info: address http://127.0.0.1:4317:443: too many colons in address
```

**根因**：Go SDK 里 `otlptracegrpc.WithEndpoint()` 只接受 `host:port`，`WithEndpointURL()` 才接受带 scheme 的 URL。原代码只用了 `WithEndpoint`，而 `OTEL_EXPORTER_OTLP_ENDPOINT` 这个环境变量本身又会被 SDK 按 URL 规范解析一次，于是两种写法各报一种错。

**修复**（`apps/otel-demo/api-gateway/main.go`，v1.0.1 已包含）：

```go
var endpointOpt otlptracegrpc.Option
if strings.HasPrefix(endpoint, "http://") || strings.HasPrefix(endpoint, "https://") {
    endpointOpt = otlptracegrpc.WithEndpointURL(endpoint)
} else {
    endpointOpt = otlptracegrpc.WithEndpoint(endpoint)
}
```

重建推送：

```bash
bash scripts/otel-sidecar/07-rebuild-api-gateway.sh
# 镜像：harbor.corp.local/library/otel-demo-api-gateway:1.0.1
```

现在启动日志干净，只剩一行 `"otel_endpoint":"http://127.0.0.1:4317"`。

**Java（order-service）和 Python（payment-service）没这个问题**，它们读的是标准 OTLP 规范 URL，`http://127.0.0.1:4317` 直接可用。

## 5. 踩坑二：验证「span 真的走了 sidecar」

sidecar 镜像是 distroless，`kubectl exec` 进不去，所以只能在**宿主机**上进 Pod 的网络命名空间读它自己的指标：

```bash
POD=$(kubectl -n otel-demo get pod -l app=api-gateway -o jsonpath='{.items[0].metadata.name}')
SB=$(crictl pods --namespace otel-demo --name "$POD" -q | head -1)
PID=$(crictl inspectp "$SB" | python3 -c 'import json,sys;print(json.load(sys.stdin)["info"]["pid"])')
nsenter -t "$PID" -n curl -s http://127.0.0.1:8888/metrics | grep -E 'receiver_accepted_spans|exporter_sent_spans|refused_spans'
```

完整脚本 `scripts/otel-sidecar/04-read-sidecar-metrics.sh`、`05-verify-all-and-trace.sh`。实测：

```
api-gateway      accepted=6     sent=12    refused=0    # 双写 jaeger+tempo，所以 sent=2×accepted
order-service    accepted=163   sent=326   refused=0
payment-service  accepted=5     sent=10    refused=0
```

打 10 次请求后 `accepted` 从 11 涨到 21，增量正好 10 —— 这条才是「span 确实经 sidecar」的硬证据。

**别用「停掉 DaemonSet 看 trace 还来不来」来证明**。之前试过 `kubectl scale ds otel-collector --replicas=0`，DS 实际没缩下去（事后仍是 1/1），那组结论不成立，已废弃。

## 6. 踩坑三：Job 探针莫名 `Connection refused`

用 busybox Job 从命名空间内访问 `http://api-gateway:8080` 时报：

```
wget: can't connect to remote host (10.102.232.44): Connection refused
```

但 Pod 3/3 Running、Endpoints 正常、Service 存在。

**根因**：`otel-demo` 开了自动注入，Job 的 Pod 也会带 `istio-proxy`。Job 启动瞬间 iptables 已经把流量重定向到 Envoy 的 15006，而 Envoy 还没起来，于是 TCP 直接被拒。

**修法**：探测类 Pod 显式关注入。

```yaml
template:
  metadata:
    annotations:
      sidecar.istio.io/inject: "false"
```

这是排查阶段的时序问题，不是业务故障 —— 真实业务流量有 readiness 兜着，不受影响。

## 7. 端到端验证（可复现）

```bash
bash scripts/otel-sidecar/06-trace-by-id.sh
```

脚本做三件事：起一个关注入的 busybox Job POST `/api/checkout`；从响应体里取 `trace_id`（api-gateway 会把 trace_id 原样回给客户端，这个设计很省事）；去 Tempo 按 trace_id 取整条链路。

实测响应：

```json
{"order_id":"ORD-1797146408752-8231","status":"PAID","amount":898.2,"discount":99.8,
 "trace_id":"b57d85b11e435605d8c3ea7eb157148b","elapsed_ms":453}
```

Tempo 里这条 trace **14 个 span，跨 3 个服务**：

```
api-gateway      | POST /api/checkout         | SERVER
api-gateway      | gateway.calc_discount      | INTERNAL
api-gateway      | HTTP POST                  | CLIENT      → order-service
order-service    | POST /orders               | SERVER
order-service    | order.place                | INTERNAL
order-service    | POST                       | CLIENT      → payment-service
order-service    | SETEX ×2                   | CLIENT      → redis
payment-service  | POST /charge               | SERVER
payment-service  | POST /charge http receive  | INTERNAL
payment-service  | POST /charge http send ×2  | INTERNAL
payment-service  | bank.gateway_call          | INTERNAL
```

注意：SKU 必须是 order-service 认识的（`SKU-A100` / `SKU-B200` / `SKU-C300`），否则会返回 400 `unknown sku`；同一 `trace_id` 第二次请求会命中幂等缓存（`elapsed_ms` 从 453 掉到 13），那条 trace 只有 2 个服务，别误判成链路断了。

## 8. 日常操作

**改 sidecar 配置**（采样率、加过滤）：

```bash
kubectl -n otel-demo edit cm otel-sidecar-config   # 改完不会自动生效
kubectl -n otel-demo rollout restart deploy api-gateway order-service payment-service
```

**摘掉某个服务的 sidecar**：`kubectl -n otel-demo edit deploy <svc>`，删掉 `otel-collector` 容器和 `otel-sidecar-config` 挂载，同时把 `OTEL_EXPORTER_OTLP_ENDPOINT` 改回 `otel-collector.monitoring.svc.cluster.local:4317`。

**扩到其他命名空间**：`02-inject-sidecar.py` 里的 `NAMESPACE`/`DEPLOYS`/endpoint 写法按需改；Java/Python 用带 `http://` 的 URL，Go 用当前 v1.0.1+ 镜像就两种都兼容。

**规模化建议**：现在这套是「脚本改 Deployment」，服务一多就该上 OpenTelemetry Operator（`Instrumentation` CR 自动注入 + `OpenTelemetryCollector` CR 管 sidecar 配置），本环境暂未装。