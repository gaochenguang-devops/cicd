---
title: OpenTelemetry 使用手册
service: otel
type: usage
env: [dev, test, prod]
version: 0.1xx
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/otel/
---

# OpenTelemetry 使用手册

> 两个高频问题：**「新服务怎么接进来」**、**「接了但 Jaeger 里没有」**。

## 1. 开始之前

```bash
kubectl -n otel-sidecar get pod -l app=otel-collector -o wide     # 每节点一个 Running
kubectl -n otel-demo get pod                                       # 4 个服务 Running
```

**判据**：collector Pod 数 = 节点数。少一个意味着那个节点的应用发不出去（如果用的是 sidecar 就无所谓，见下）。

**Collector 自检**：

```bash
POD=$(kubectl -n otel-sidecar get pod -l app=otel-collector -o jsonpath='{.items[0].metadata.name}')
kubectl -n otel-sidecar exec $POD -- wget -qO- http://localhost:13133/    # {"status":"Server available"}
kubectl -n otel-sidecar logs $POD --tail=30
```

**判据**：`health_check` 返回 available，日志里有 `Everything is ready. Begin running and processing data.`

## 2. 第一次上手：把一个服务接进链路（10 分钟）

### 第 1 步：决定用哪种接入方式

| 方式 | 怎么工作 | 适合 | 侵入性 |
|---|---|---|---|
| **Sidecar** | Pod 里多一个 collector 容器，应用发 `localhost:4317` | 需要独立采样/脱敏的服务 | 零代码，改 Deployment |
| **DaemonSet + env** | 应用直接发到节点 IP 的 4317 | 大批量、统一策略 | 零代码，改 env |
| **SDK 直连** | 应用里初始化 SDK 发远端 | 需要精细控制 span | 要改代码 |

**本环境主力是 Sidecar**（用户明确要求的方式）。完整配置见 [`07-config/OpenTelemetry-Sidecar接入.md`](../07-config/OpenTelemetry-Sidecar接入.md)，这里给最小可用版。

### 第 2 步：注入 sidecar

给 Deployment 加一个容器 + 环境变量：

```yaml
spec:
  template:
    spec:
      containers:
      - name: myapp
        env:
        - name: OTEL_EXPORTER_OTLP_ENDPOINT
          value: "http://localhost:4317"          # 指向同 Pod 的 sidecar
        - name: OTEL_SERVICE_NAME
          value: "myapp"                          # Jaeger 下拉框显示这个名字
        - name: OTEL_RESOURCE_ATTRIBUTES
          value: "deployment.environment=prod,service.version=1.0.10"
        - name: OTEL_TRACES_EXPORTER
          value: "otlp"
        - name: OTEL_METRICS_EXPORTER
          value: "otlp"
      - name: otel-collector                       # sidecar
        image: otel/opentelemetry-collector-contrib:0.1xx.0
        args: ["--config=/etc/otel/config.yaml"]
        ports:
        - {name: otlp-grpc, containerPort: 4317}
        - {name: otlp-http, containerPort: 4318}
        volumeMounts:
        - {name: otel-config, mountPath: /etc/otel}
        resources:
          requests: {cpu: 50m, memory: 64Mi}
          limits:   {cpu: 200m, memory: 256Mi}
      volumes:
      - name: otel-config
        configMap: {name: otel-sidecar-config}
```

**两个关键点**：

| 点 | 为什么 |
|---|---|
| `OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4317` | 因为 sidecar 和业务在同一个 Pod，共享 network namespace，`localhost` 直达 |
| `OTEL_SERVICE_NAME` | 不设就是 `unknown_service`，Jaeger 里全挤在一起分不出来 |

### 第 3 步：应用侧「零代码」怎么做到

**Java**：挂 javaagent，不改一行业务代码：

```dockerfile
ENV JAVA_TOOL_OPTIONS="-javaagent:/otel/opentelemetry-javaagent.jar"
COPY opentelemetry-javaagent.jar /otel/
```

**Go / Python / Node**：用 OTel 的 auto-instrumentation（eBPF 或语言级 hook），或在 `main` 里两行初始化：

```go
// Go：这两行是唯一改动
tp := sdktrace.NewTracerProvider(sdktrace.WithBatcher(otlptracegrpc.NewClient()))
otel.SetTracerProvider(tp)
```

**这就是「无代码侵入」的实质**：Java 靠 agent 字节码增强（真正零改动）；其他语言靠初始化钩子（约 2 行）。**业务逻辑一行不改。**

### 第 4 步：验证

```bash
# ① sidecar 起来了
kubectl -n <ns> get pod -l app=myapp -o jsonpath='{.items[0].spec.containers[*].name}'; echo
# 期望：myapp otel-collector

# ② sidecar 收到了数据
kubectl -n <ns> logs <pod> -c otel-collector --tail=30 | grep -i 'traces'

# ③ Jaeger 里有这个服务
curl -sk https://jaeger.corp.local/api/services | jq -r '.data[]' | grep myapp

# ④ 打一笔请求再查
curl -s http://myapp.prod-app.svc:8080/health
sleep 10
curl -sk "https://jaeger.corp.local/api/traces?service=myapp&lookback=10m&limit=3" | jq '.data | length'
```

**判据**：④ 返回 ≥ 1。

## 3. 日常任务

### 任务 A：看 Collector 处理了多少数据

```bash
POD=$(kubectl -n otel-sidecar get pod -l app=otel-collector -o jsonpath='{.items[0].metadata.name}')
kubectl -n otel-sidecar exec $POD -- wget -qO- http://localhost:8888/metrics \
  | grep -E 'otelcol_receiver_accepted_spans|otelcol_exporter_sent_spans|otelcol_exporter_send_failed_spans'
```

**怎么读**：

| 指标 | 含义 | 异常 |
|---|---|---|
| `receiver_accepted_spans` | 收进来的 span 数 | 一直是 0 → 应用没发 |
| `exporter_sent_spans` | 成功发出去的 | 比 accepted 少很多 → 下游有问题 |
| `exporter_send_failed_spans` | 失败的 | > 0 → 立刻查下游 |

**判据**：`accepted ≈ sent`，`failed = 0`。

### 任务 B：改采样率

```bash
kubectl -n otel-sidecar get cm otel-collector-config -o yaml > /tmp/oc.yaml
```

编辑 `processors`：

```yaml
processors:
  probabilistic_sampler:
    sampling_percentage: 10          # 百分比，10 = 采 10%
  tail_sampling:                      # 更聪明的做法：错误全留
    decision_wait: 10s
    policies:
      - name: errors
        type: status_code
        status_code: {status_codes: [ERROR]}
      - name: sample-rest
        type: probabilistic
        probabilistic: {sampling_percentage: 5}
  batch:
    send_batch_size: 512
    timeout: 5s
  memory_limiter:
    check_interval: 1s
    limit_mib: 200
```

应用：

```bash
kubectl -n otel-sidecar apply -f /tmp/oc.yaml
kubectl -n otel-sidecar rollout restart ds/otel-collector
```

| processor | 作用 | 不配的后果 |
|---|---|---|
| `probabilistic_sampler` | 按比例丢 | 100% 采会把 Jaeger 的 5Gi 几天写满 |
| `tail_sampling` | 先看完整 trace 再决定 | 错误请求可能被随机丢掉 |
| `batch` | 攒批发送 | 每个 span 一个请求，CPU 和网络都浪费 |
| `memory_limiter` | 内存超限就拒收 | OOMKilled，采集中断 |

### 任务 C：Colicector 内存一直涨 / OOMKilled

```bash
kubectl -n otel-sidecar top pod -l app=otel-collector
kubectl -n otel-sidecar describe pod <pod> | grep -A3 'Last State'
```

**三个修法，按优先级**：

1. 加 `memory_limiter`（必须有，`limit_mib` 设为容器 limit 的 80%）
2. 减小 `batch.send_batch_size`（512 → 256）
3. 提 `resources.limits.memory`

**注意**：`memory_limiter` 要放在 `processors` 的**第一位**，否则不生效。

### 任务 D：metric 没进 Prometheus

```bash
# ① collector 的 prometheus exporter 在监听
POD=$(kubectl -n otel-sidecar get pod -l app=otel-collector -o jsonpath='{.items[0].metadata.name}')
kubectl -n otel-sidecar exec $POD -- wget -qO- http://localhost:8889/metrics | head -5

# ② Prometheus 有没有抓它
curl -sk --get https://prometheus.corp.local/api/v1/query \
  --data-urlencode 'query=up{job=~".*otel.*"}'
```

**判据**：② 有结果且 `value=1`。没有的话要在 Prometheus 加 `scrape_configs`（`job_name: otel-collector`，target `otel-collector.otel-sidecar.svc:8889`）。

### 任务 E：数据重复（一条 trace 出现两次）

```bash
# 看是不是既有 sidecar 又有 DaemonSet 都在发
kubectl get pod -A -o json | jq -r '.items[] | select([.spec.containers[].name] | index("otel-collector")) | "\(.metadata.namespace)/\(.metadata.name)  \(.spec.containers|length)"'
```

**原因**：业务 Pod 里有 sidecar，同时 DaemonSet 也接收同一节点流量。

**修法**：二选一。要么删 sidecar 只留 DaemonSet（应用 env 指向节点 IP），要么给 DaemonSet 加 `drop` 规则排除已有 sidecar 的命名空间。

### 任务 F：Jaeger 里有服务名但 trace 是空的

```bash
# 看 exporter 是否真的发到 jaeger
kubectl -n <ns> logs <pod> -c otel-collector --tail=50 | grep -iE 'jaeger|4317|error'
```

| 日志 | 原因 | 修法 |
|---|---|---|
| `connection refused` | Jaeger collector 没起 | `kubectl -n tracing get pod` |
| `deadline exceeded` | 网络慢 / Jaeger 过载 | 加 timeout，降采样 |
| `rpc error: code = Unavailable` | 服务名/端口错 | 改 exporter 的 `endpoint` |
| 无任何日志 | 应用根本没发 | 查任务的第 4 步 ①② |

## 4. 权限与角色

OTel 没有用户体系。**Collector 的 4317 端口不要暴露到集群外**——任何人都能往里灌数据，直接把存储写满。

**RBAC**：`k8sattributes` 需要读 Pod 的权限；DaemonSet 需要 `hostPath` 读 `/var/log/pods`（如果采日志）。

## 5. 三条红线

1. **不要不设 `OTEL_SERVICE_NAME`**。全变 `unknown_service`，Jaeger 的下拉框就一个选项，链路功能等于废了。
2. **不要不加 `memory_limiter`**。Collector 是 OOM 高发组件，一旦 OOMKilled，采集直接断，而你不会立刻发现（图还显示旧数据）。
3. **不要同时用 sidecar 和 DaemonSet 采同一批 Pod**。数据会翻倍，存储翻倍，而且两边的 span 会因为 `spanID` 不同而出现「两条几乎一样的 trace」。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| Jaeger 无新服务 | `services` API | 应用没发 / 采样 0 |
| 服务名 `unknown_service` | 看 Pod env | 没设 `OTEL_SERVICE_NAME` |
| span 数不涨 | `:8888/metrics` | 应用没发 |
| `send_failed` > 0 | `logs` | 下游挂了 |
| Collector OOMKilled | `describe pod` | 无 `memory_limiter` |
| 数据重复 | 查容器列表 | sidecar + DaemonSet 并存 |

完整 sidecar 配置（含 Java agent 挂载、Go/Python 初始化）见 [`07-config/OpenTelemetry-Sidecar接入.md`](../07-config/OpenTelemetry-Sidecar接入.md)。
