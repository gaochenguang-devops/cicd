---
title: Jaeger 使用手册
service: jaeger
type: usage
env: [dev, test, prod]
version: 2.23.0
status: active
owner: Morning
updated: 2026-12-13
paths: manifests/tracing/
---

# Jaeger 使用手册

> 一条主线：**「接口慢了/报错了」→ 找到那条 trace → 看出是哪一跳**。

## 1. 开始之前

```bash
kubectl -n tracing get pod                        # jaeger 各组件 Running
curl -sk -o /dev/null -w '%{http_code}\n' https://jaeger.corp.local/api/services    # 200
curl -sk https://jaeger.corp.local/api/services | jq -r '.data[]'                   # 服务列表
```

**判据**：`/api/services` 返回服务名列表（如 `api-gateway`、`order-service`）。返回空数组说明一条数据都没进来。

**打不开时**（`ERR_INVALID_RESPONSE`）：

```bash
# ① Jaeger 自身是否正常
kubectl -n tracing port-forward svc/jaeger-query 16686:16686 &
curl -s -o /dev/null -w '%{http_code}\n' http://localhost:16686/
```

**判据**：本地 port-forward 能开 → 问题在 gateway，不在 Jaeger。这一步能立刻把范围砍一半。

## 2. 第一次上手：查一条慢请求（6 分钟）

### 第 1 步：确认有数据

```bash
curl -sk "https://jaeger.corp.local/api/services" | jq -r '.data[]'
```

**看到什么**：

```
api-gateway
order-service
payment-service
istio-ingressgateway
```

**判据**：列表里有你要查的服务。

### 第 2 步：按服务 + 耗时筛

```bash
# 最近 1 小时，order-service 里耗时 > 500ms 的 trace
curl -sk --get "https://jaeger.corp.local/api/traces" \
  --data-urlencode 'service=order-service' \
  --data-urlencode 'lookback=1h' \
  --data-urlencode 'limit=20' \
  --data-urlencode 'minDuration=500ms' \
  | jq -r '.data[] | "\(.traceID)\t\(.spans|length) spans\t\(.spans[0].duration/1000)ms"'
```

**输出示例**：

```
a1b2c3d4e5f60718	12 spans	1832ms
```

**判据**：能拿到 `traceID`。

**注意 `minDuration` 的单位**：写 `500ms`、`2s`。写成 `500` 会被当成微秒（几乎不过滤）。

### 第 3 步：看这条 trace 的调用树

```bash
curl -sk "https://jaeger.corp.local/api/traces/a1b2c3d4e5f60718" \
  | jq -r '.data[0].spans[] | "\(.startTime/1000|floor)\t\(.duration/1000)ms\t\(.operationName)\t\(.process.serviceName)\t\(.tags[]? | select(.key=="http.status_code") | .value // "")"' | sort -n
```

**输出示例**：

```
...  12ms   GET /api/orders      api-gateway     200
...  1790ms  POST /order/create  order-service   200
...  1750ms  SET order:123       redis
```

**判据**：一眼看出 `order-service` 占了 1790ms，其中 1750ms 在 redis。

**这一步就是链路的全部价值**——不用猜，直接指到那一跳。

### 第 4 步：UI 里看更直观

`https://jaeger.corp.local` → `Service: order-service` → `Min Duration: 500ms` → `Find Traces` → 点一条。

**看到什么**：

| 区域 | 内容 |
|---|---|
| 顶部 | Trace 总耗时、span 数、服务数 |
| 中间瀑布图 | 每个 span 一条横条，长度 = 耗时，缩进 = 调用层级 |
| 右侧 | 选中 span 的 `Tags`（状态码/URL）、`Logs`（异常栈） |
| 底部 | `Trace Timeline` 按时间排的事件 |

**红色/橙色 span = 有错误**，点开 `Logs` 能看到异常信息。

## 3. 日常任务

### 任务 A：从 traceID 反查日志（和 ELK 联动）

拿到 traceID 后：

```bash
kubectl -n elk exec elasticsearch-0 -- curl -s -u elastic:$ELASTIC_PASSWORD \
  'localhost:9200/logs-app-*/_search?pretty' -H 'Content-Type: application/json' -d '{
  "size": 100, "sort": [{"@timestamp":"asc"}],
  "query": {"match_phrase": {"message": "a1b2c3d4e5f60718"}}
}' | jq -r '.hits.hits[]._source | "\(.["@timestamp"]) \(.kubernetes.pod.name) \(.message)"'
```

**前提**：应用日志里打了 traceID。OTel 的 MDC/日志集成会自动注入 `trace_id` 字段——检查一条日志里有没有 `trace_id`。

**为什么这一步重要**：链路告诉你「哪一跳慢」，日志告诉你「那一跳具体报了什么」。两者用 traceID 串起来就是完整证据链。

### 任务 B：看服务依赖拓扑

```bash
curl -sk "https://jaeger.corp.local/api/dependencies?endTs=$(date +%s000)&lookback=3600000" | jq -r '.data[] | "\(.parent) -> \(.child) (\(.callCount))"'
```

**输出示例**（2026-12-14 实测）：

```
api-gateway -> order-service (4)
order-service -> payment-service (2)
```

**用途**：新服务上线后确认「有没有真的被调用到」；故障时确认「影响面有多大」。

> **图是空的时候先别怀疑配置**：依赖图查的是 Prometheus 的 servicegraph 指标，
> 只要近 5 分钟没有真实流量，序列就被判 stale 掉，图立刻变空。
> 本环境有 `otel-demo/traffic-gen` 每 30 秒打一轮保底。排查见运维手册 §10.1。

### 任务 B2：看 QPS、错误率、P95（Monitor 页）

**UI 位置**：顶部菜单 `Monitor`。左边选服务，右上选 Span Kind 和时间窗。

看三块：

| 面板 | 含义 | 什么时候看 |
| --- | --- | --- |
| Request Rate | 每秒调用数 | 流量突增/突降、发布后是否还有请求 |
| Error Rate | 错误占比（`STATUS_CODE_ERROR` / 全部） | 故障时最直观的一眼 |
| P95 Latency | 95% 请求的耗时上限 | 用户抱怨"慢"、定位抖动 |

**Span Kind 怎么选**：

- `server`：这个服务**被调用**的视角（入口流量）——看"我这个服务对外表现如何"
- `client`：这个服务**调下游**的视角——看"我依赖的下游慢不慢"
- 叶子服务（如 payment-service）没有 client 数据，选了是空的，正常

**命令行版**（注意 `step` 是**毫秒**、`spanKind` 要**小写**，写错会 400）：

```bash
J=$(kubectl -n tracing get svc jaeger-ui -o jsonpath='{.spec.clusterIP}')
E=$(date +%s); S=$(( E - 3600 ))

# QPS
curl -s "http://$J:16686/api/metrics/calls?service=api-gateway&spanKind=server&start=$S&end=$E&step=60000&ratePerMinute=true"
# 错误率
curl -s "http://$J:16686/api/metrics/errors?service=api-gateway&spanKind=server&start=$S&end=$E&step=60000&ratePerMinute=true"
# P95
curl -s "http://$J:16686/api/metrics/latencies?service=api-gateway&spanKind=server&quantile=0.95&start=$S&end=$E&step=60000"
```

值是 `metrics[0].metricPoints[-1].gaugeValue.doubleValue`。2026-12-14 实测：
api-gateway QPS 0.07、P95 190ms、错误率 0。

> **Monitor 页空白但 trace 能正常查**：说明 trace 存储没问题，是 Prometheus 侧的
> `traces_span_metrics_*` 别名缺失或数据不足 10 分钟。见运维手册 §10.2，别去重启 Jaeger。

#### 表格里的 `< 0.1` 是什么意思（别误读成 0.1%）

Monitor 下半部分的 **Operations metrics** 表格，Request rate 和 Error rate 两列在数值
小于 0.1 时不会显示真实数字，而是统一写成 **`< 0.1 req/s`** 和 **`< 0.1%`**
（源码里就是 `value < 0.1 ? '< 0.1' : value`，**0 也会显示成 `< 0.1%`**）。

所以看到「两列都是 0.1」不代表错误率 0.1%，要看上方的图：

| 你想知道 | 看哪里 |
| --- | --- |
| Request rate 真实值 | 上方 `Request rate (req/s)` 图，Y 轴刻度 + 曲线高度 |
| Error rate 真实值 | 上方 `Error rate (%)` 图；曲线贴底 = 0，有粉色小尖 = 那一刻有错 |
| 精确数字 | 命令行查 Prometheus（见上面三个 curl） |

本环境的实测值正好**压在 0.1 这条线上**：

| operation | 真实速率 | 换算 |
| --- | --- | --- |
| `GET /api/products` | 0.105 req/s | 每 9.6 秒 1 次 |
| `POST /api/checkout` | 0.035 req/s | 每 28.7 秒 1 次 |

来源是 traffic-gen 每 30 秒发 3 次 products + 1 次 checkout（\(3/30=0.1\)、\(1/30=0.033\)）。
所以表格**有时显示 `< 0.1`、有时显示 0.11 这样的实数**，取决于取到的采样点落在 0.1 的哪一侧，
来回刷新能看到它跳。**属于正常，不是故障。**

想让数字好看点：

```bash
kubectl -n otel-demo set env deploy/traffic-gen INTERVAL=5   # 5 秒一轮 → 约 0.6 req/s
```

### 任务 C：确认某个服务到底有没有接 OTel

```bash
# ① Jaeger 里有没有它的 span（注意是 v3 路径，/api/services 在 v2.23 返回 404）
curl -sk "https://jaeger.corp.local/api/v3/services" | jq -r '.services[]' | grep <服务名>

# ② Pod 里有没有注入的环境变量
kubectl -n prod-app get deploy maven-demo -o jsonpath='{.spec.template.spec.containers[0].env}' | grep -i otel

# ③ Collector 有没有收到并转发
kubectl -n otel-sidecar logs ds/otel-collector --tail=50 | grep -i <服务名>
```

| 断在哪 | 原因 |
|---|---|
| ① 无 | 数据没到 Jaeger |
| ② 无 `OTEL_*` | 没注入（见 otel 的 sidecar 接入文档） |
| ③ 无 | 应用没发 OTLP（SDK 没初始化 / endpoint 错） |

### 任务 D：调采样率（数据太多或太少）

采样在 **Collector** 里配，不在 Jaeger：

```bash
kubectl -n otel-sidecar get cm otel-collector-config -o yaml > /tmp/oc.yaml
# processors 里改：
#   probabilistic_sampler:
#     sampling_percentage: 10      # 10% 采样
kubectl -n otel-sidecar apply -f /tmp/oc.yaml
kubectl -n otel-sidecar rollout restart ds/otel-collector
```

| 采样率 | 适合 |
|---|---|
| 100 | 测试环境，要全部 trace |
| 10 | 生产，量大时降到 1~10 |
| 0 | 关掉（不要用，等于没装） |

**注意**：采样率改低后，「某个报错请求查不到 trace」会变常见。**错误请求建议全采**（用 `tail_sampling` 按 `status_code=ERROR` 保留）。

### 任务 D2：对比两条 trace（Compare 页）

**用途**：同一个接口「慢的那条 vs 正常的那条」，一眼看出多出来的时间花在哪个 span 上。
比看单条链路快得多。

**前提**：两条 trace 要**可比**——同一接口、或同一请求在不同版本/实例上的两次执行。
拿 `GET /api/products` 和 `POST /api/checkout` 对比没有意义（span 结构天然不同）。

#### trace ID 从哪来（三个入口，后两个不用手输）

| 入口 | 操作 | 是否需要 ID |
| --- | --- | --- |
| ① Search 结果页 | 勾选两条 → 点 `Compare Traces` | **不用**，最省事 |
| ② Compare 页顶部 A/B 下拉 | 点 `Select a Trace...` 选最近的 trace | 不用 |
| ③ 已知 ID | 顶部搜索框 `Lookup by Trace ID`，或直接拼 URL | 需要 |

**入口 ①（推荐）**：

1. Search 页选 `Service` + `Span Name` + `Lookback`
2. `Find Traces`
3. 表格左列勾选两条（右上角会显示 `2 Selected for comparison`）
4. 点 `Compare Traces`

**入口 ③（拼 URL，适合贴给别人）**：

```
https://jaeger.corp.local/trace/<ID-A>...<ID-B>?cohort=<ID-A>&cohort=<ID-B>
```

**trace ID 本身可以从这些地方拿**：

```bash
# a) traffic-gen（本环境演示流量，日志里直接打 trace_id）
kubectl -n otel-demo logs deploy/traffic-gen --tail=20 | grep -o 'trace_id=[a-f0-9]*'

# b) 任意 Pod 的应用日志（DM 的日志里带 trace_id 字段）
kubectl -n otel-demo logs deploy/api-gateway --tail=50 | grep -o '"trace_id":"[a-f0-9]*"'

# c) 直接问 Jaeger API（最近 20 条）
curl -sk "https://jaeger.corp.local/api/traces?service=api-gateway&limit=20&lookback=1h" \
  | jq -r '.data[].traceID'

# d) ELK 里按业务字段反查（日志 → trace 的正向联动）
#    Kibana: service.name:"api-gateway" and order_id:"ORD-xxx"   看 trace_id 字段
```

UI 里也有现成的复制按钮：trace 详情页标题旁、Compare 页 A/B 标题旁的复制图标。

#### 结果怎么读

| 视觉 | 含义 |
| --- | --- |
| 灰色 span | A、B 两条 trace 都有 |
| **红色** span | 只在 **A** 里有（B 缺这个环节） |
| **绿色** span | 只在 **B** 里有（A 缺这个环节） |
| 表格 `-1 / -100%` | A 比 B 多 1 个该 span，占比差 100% |
| 表格 `+1 / 100%` | B 比 A 多 1 个 |

**典型发现**：慢的那条多出一段 `gateway.calc_discount` → 说明耗时在业务逻辑不在下游；
或者 slow 那条的 `order-service POST /orders` 时长翻倍 → 问题在 order-service 内部。

#### 本环境实测样例（2026-12-14）

```
A: 8eba761e09ec5b47beaa85b686103b17   POST /api/checkout   4.4ms  7 spans
B: 72b898c889694b2b6c0f375764f3074e   GET  /api/products   29μs   2 spans
```

对比结果里 A 侧红色标出 `gateway.calc_discount`、`order-service POST /orders`、`order.place`
等 7 个 span，B 侧绿色标出 `gateway.list_products`——正是两个接口的结构差异。

### 任务 E：存储满了

```bash
kubectl -n tracing exec deploy/jaeger -- du -sh /badger
kubectl -n tracing get pvc jaeger-badger
```

**三个处理方向**：

1. 扩 PVC（longhorn 支持在线扩）
2. 降采样（任务 D）
3. 缩短保留（Jaeger 2.x 用 `--badger.ephemeral=false --badger.span-store-ttl`，或靠 Collector 侧限流）

**不要手删 badger 目录里的文件**——那是 LSM 结构，手删会损坏整个库。

### 任务 F：`ERR_INVALID_RESPONSE` 怎么修（本环境真实案例）

现象：浏览器打开 `https://jaeger.corp.local/` 报 `ERR_INVALID_RESPONSE`，但 `curl` 可能也失败或返回乱码。

**根因**：gateway（nginx）的 `jaeger.corp.local` server 块里 `proxy_pass` 指了 `https://` 上游，但上游是 http，或没配 `proxy_ssl_server_name`，nginx 直接把非 HTTP 数据回给了浏览器。

**诊断**：

```bash
kubectl -n gateway exec deploy/gateway -- cat /etc/nginx/conf.d/jaeger.conf
kubectl -n gateway exec deploy/gateway -- nginx -t
kubectl -n gateway logs deploy/gateway --tail=30 | grep -i jaeger
```

**正确写法**：

```nginx
server {
  listen 443 ssl;
  server_name jaeger.corp.local;
  ssl_certificate     /etc/nginx/certs/tls.crt;
  ssl_certificate_key /etc/nginx/certs/tls.key;

  location / {
    proxy_pass http://jaeger-query.tracing.svc:16686;      # 注意是 http
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_read_timeout 300s;                                # 查大 trace 会慢
  }
}
```

**改完生效**（不中断业务）：

```bash
kubectl -n gateway exec deploy/gateway -- nginx -t && \
kubectl -n gateway exec deploy/gateway -- nginx -s reload
```

**判据**：`curl -sk -o /dev/null -w '%{http_code}\n' https://jaeger.corp.local/` 返回 `200`。

**注意**：`nginx -s reload` 是平滑的，不断连接。**但 `nginx -t` 必须在前**——配置有错时 reload 会失败但旧配置继续跑，你会以为改了没生效。

## 4. 权限与角色

Jaeger **没有认证**，靠 gateway Basic Auth（`monitoring` / `GATEWAY_BASIC_PASS`）。

**风险**：trace 里有 URL、参数、有时还有 token。别把入口开放到公网。

## 5. 三条红线

1. **不要手删 badger 数据目录**。LSM 结构，手删文件会让整个库不可读，只能清空重来（历史 trace 全丢）。
2. **不要在 gateway 里给 Jaeger 配 `proxy_pass https://`**。Jaeger 的 query 是 http 端口，配 https 就是 `ERR_INVALID_RESPONSE` 的直接原因。
3. **不要把 `minDuration` 当毫秒用**。不带单位时 Jaeger 按微秒算，`500` 等于 0.5ms，等于没过滤。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| `ERR_INVALID_RESPONSE` | `port-forward` 本地测 | gateway 的 `proxy_pass` 协议错 |
| `/api/services` 空 | `logs ds/otel-collector` | 没数据进来 |
| 服务有但没 trace | 看 Pod 的 `OTEL_*` env | 没注入 SDK |
| trace 断成两段 | 查 header 传递 | 某跳丢了 `traceparent` |
| 查询超时 | 缩小 `lookback` | badger 单机数据多 |
| 存储不写 | `du -sh /badger` | 5Gi 满 |

数据怎么进来的完整链路见 [`../otel/07-配置/OpenTelemetry-Sidecar接入.md`](../../otel/07-配置/OpenTelemetry-Sidecar接入.md)。
