---
title: OpenTelemetry 微服务实战：Go + Java + Python 三语言链路打通
service: otel
type: design
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-13
---

# OpenTelemetry 微服务实战：Go + Java + Python 三语言链路打通

> 实测环境：单节点 K8s 
>
> `pxe-boot-test-1`
>
> （K8s v1.32.13 / 16C 32.9GB）
> 实测时间：2026-12-10
> 配套：
>
> `apps/otel-demo/`
>
> （源码）、
>
> `manifests`
>
>  直接 apply、
>
> `scripts/otel-demo/`
>
> （压测与截图）
> 前置：《Jaeger 分布式追踪》《OpenTelemetry 可观测性》—— Jaeger 与 Collector 已就绪



***

## 0. 这篇文档能让你做到什么

前面两项已经装好了**后端**（Jaeger 存 trace、Collector 收数据），但一直在用 `curl` 手工往 4318 灌假 span 来验证。那验证的是 "管道通不通"，不是 "应用能不能用"。

这篇是**真实微服务项目**的完整落地：



* 三个服务、三种语言、三种埋点范式，**一条 trace 串起来**

* 下单 → 校验 → 扣款 → 落库，真实的业务链路，不是 echo 服务

* 有真实的错误路径（10% 拒付），能在 Jaeger 里看到错误如何**从下游一路红到上游**

* 压测数据：150 请求 / QPS 44.4 / P50 135ms / 5xx 为 0

装完之后你能回答的问题从 "Jaeger 装了没" 变成：



* 这个接口慢了 200ms，慢在网关、订单服务还是支付服务？

* 用户说支付失败了，到底是被银行拒了还是我们代码报错？

* 这条链路上 Redis 查询花了几毫秒？

* 日志里看到一个 `trace_id`，**点一下就跳到这条链路的瀑布图**（10.3 节）

* Grafana 里有一张**服务拓扑图**，节点和边都是从真实流量算出来的，不是手画的（10.4 节）

* 同一条 trace 里既能看到"应用逻辑花了多久"，也能看到"网络这一跳花了多久"（10.5 节）



***

## 1. 架构与设计决策

### 1.1 链路全貌



```
                        ┌─────────────────────────────────────────┐
   压测 / 浏览器  ──────▶│  api-gateway  (Go 1.23)                 │
   :30081               │  otelhttp 中间件 → server span          │
                        │  手工 span: gateway.calc_discount       │
                        └───────────────┬─────────────────────────┘
                                        │ HTTP POST /orders
                                        │ traceparent 头自动注入
                                        ▼
                        ┌─────────────────────────────────────────┐
                        │  order-service  (Java 21 / SpringBoot)  │
                        │  -javaagent 零代码埋点                   │
                        │  自动: SpringMVC / RestClient / Lettuce │
                        │  手工: @WithSpan order.place            │
                        └───────┬─────────────────────┬───────────┘
                                │ Redis               │ HTTP POST /charge
                                ▼                     ▼
                    ┌───────────────────┐  ┌──────────────────────────┐
                    │ redis:7-alpine    │  │ payment-service (Python) │
                    │ GET / SETEX       │  │ FastAPI + 自动埋点        │
                    └───────────────────┘  │ 手工: bank.gateway_call   │
                                           └──────────────────────────┘
                                                        │
                    三门语言的 span 全部走 OTLP gRPC :4317
                                                        ▼
                        ┌─────────────────────────────────────────┐
                        │  monitoring/otel-collector (DaemonSet)  │
                        │  receivers: otlp                        │
                        │  processors: memory_limiter,k8sattributes,batch
                        │  exporters: otlp/jaeger + otlp/tempo    │
                        └──────┬──────────────────────────┬───────┘
                               ▼                          ▼
        ┌──────────────────────────────┐  ┌────────────────────────────────┐
        │ tracing/jaeger v2.23 (Badger)│  │ monitoring/tempo 2.6 (local)   │
        │ UI :30686 / jaeger.corp.local│  │ :3200，Grafana 的 trace 视图    │
        └──────────────────────────────┘  └────────────────────────────────┘
```

一条下单请求，在 Jaeger 里是 **19 个 span、7 层深度**——其中应用贡献 14 个（3 个服务），Envoy sidecar 贡献 5 个。Tempo 里是同一份数据，Collector 双写，两边各存一份，互不依赖。

> 上面画的方框是"应用视角"。打开 `istio-injection` 之后，每个业务 Pod 外还套了一层 Envoy sidecar，
> 它额外贡献 5 个 span（`api-gateway.otel-demo` 2 个、`order-service.otel-demo` 2 个、`payment-service.otel-demo` 1 个），
> 并且和应用 span 共享同一个 `trace_id`。代理视角的价值是能看到"网络这一跳花了多久"，而那正是应用代码看不见的部分 —— 见 10.5 节。

### 1.2 为什么选三个语言，而不是一个

这不是为了炫技。**OTel 最大的卖点就是跨语言统一**，如果只用一种语言做 demo，恰恰证明不了这件事。

三种语言在 OTel 生态里正好代表三条主流路线：



| 语言     | 埋点方式                               | 代码改动量                 | 代表场景              |
| ------ | ---------------------------------- | --------------------- | ----------------- |
| Go     | SDK 手工 + `otelhttp` 中间件            | 中（十几行装配 + 每处业务加 span） | 新写的网关、边车、基础设施组件   |
| Java   | `-javaagent` 零代码                   | **0**（只加启动参数）         | 存量 Spring Boot 系统 |
| Python | SDK + 自动 instrumentation + 手工 span | 小（初始化十几行）             | 数据服务、脚本类服务        |

**这三行几乎覆盖了企业里 80% 的接入诉求。** 会了这三个，剩下的 Rust/Node/.NET 都是同一套思路换语法。

### 1.3 为什么没有 MySQL

原本想加 MySQL 让链路更像 "真电商"，但**节点 CPU requests 已经 92%**（部署前剩 770m，Jaeger 又吃掉 200m）。MySQL 单实例 requests 至少 500m，加不进去。

替代方案：用 **Redis 同时承担 "订单存储" 和 "幂等键"**。好处是：



* 一个 `redis:7-alpine` 只要 50m / 64Mi

* Redis 的 `GET` / `SETEX` 在 trace 里照样是清晰的 DB 类 span，**教学效果和 MySQL 一样**

* 少一个组件，少一处故障点

这个取舍写进代码注释里了。真实项目当然该用 MySQL，那时候 span 会变成 `SELECT orders`，形状完全一样。

### 1.4 资源账（这是最硬的约束）



| 组件                       | requests         | limits         | 实测占用（`kubectl top`） |
| ------------------------ | ---------------- | -------------- | ------------------- |
| redis                    | 50m / 64Mi       | 200m / 128Mi   | 7m / 12Mi           |
| payment-service (Python) | 100m / 192Mi     | 500m / 384Mi   | 3m / 43Mi           |
| order-service (Java)     | 150m / 512Mi     | 800m / 768Mi   | 2m / 284Mi          |
| api-gateway (Go)         | 100m / 128Mi     | 500m / 256Mi   | 1m / 6Mi            |
| **合计**                   | **400m / 896Mi** | 2000m / 1544Mi | **13m / 345Mi**     |

实测占用远低于 requests —— 这是好事（有突发余量），但注意**调度是按 requests 算的**，所以哪怕实际只用 13m，节点也得先腾出 400m 才能把这套东西塞进去。

`cpu` 这一列在空载时几乎是 0，压测跑到 QPS 44 时 api-gateway 会涨到 60\~80m、order-service 到 120m 左右（Java 吃 CPU 最多）。

部署后节点 CPU requests 从 92% 变成 **97%（7830m/8000m）**，**这是这套集群当前最紧的地方**，再加任何组件前先 `kubectl describe node` 看一眼。

Java 给 512Mi 是因为 Spring Boot 空跑就要 300\~400Mi。用 `-XX:MaxRAMPercentage=70` 让它按 limit 自己算堆，比写死 `-Xmx350m` 更能适应后续调规格。



***

## 2. 三个服务详解

源码在 `apps/otel-demo/`，一共 21 个文件，都能独立读懂。



```
apps/otel-demo/
├── api-gateway/          # Go
│   ├── main.go           # 全部逻辑（约 330 行）
│   ├── go.mod
│   └── Dockerfile        # 多阶段，最终 22MB
├── order-service/        # Java
│   ├── pom.xml
│   ├── src/main/java/com/corp/order/
│   │   ├── OrderServiceApplication.java
│   │   ├── model/Dtos.java
│   │   ├── client/PaymentClient.java
│   │   ├── service/OrderService.java
│   │   └── web/OrderController.java
│   ├── src/main/resources/{application.yml, logback-spring.xml}
│   └── Dockerfile
├── payment-service/      # Python
│   ├── app.py
│   ├── requirements.txt
│   └── Dockerfile
├── k8s/                  # 5 个清单
└── loadgen/load.py       # 压测
```

### 2.1 api-gateway（Go）：手工埋点 + 中间件

**只有两个文件能跑起来**（`main.go` + `go.mod`），零第三方 Web 框架，用的 `net/http`。依赖只有 OTel 那几个包。

核心是这三处：



```
// ① 出站客户端被 otelhttp 包了一层
//    从此所有经过它的请求都会自动产生 CLIENT span，
//    并自动注入 traceparent 头 —— 跨语言串联全靠这一行
var httpClient = &http.Client{
    Transport: otelhttp.NewTransport(http.DefaultTransport),
    Timeout:   10 * time.Second,
}

// ② 入站 handler 被 otelhttp 包了一层
//    自动从上游取 traceparent、创建 server span、记录状态码
mux.Handle("/api/checkout",
    otelhttp.NewHandler(http.HandlerFunc(handleCheckout), "POST /api/checkout"))

// ③ 业务内部手工开 span
func calcDiscount(ctx context.Context, req *CheckoutRequest) float64 {
    _, span := tracer.Start(ctx, "gateway.calc_discount")
    defer span.End()
    span.SetAttributes(attribute.Float64("discount.rate", rate), ...)
}
```

**为什么&#x20;**`calcDiscount`**&#x20;这种纯内存计算也值得开 span？**

因为当客诉说 "这个用户明明该打 9 折" 时，你需要的是**可查询的证据**，而不是翻日志猜。现在直接在 Jaeger 里点开 `gateway.calc_discount`，`discount.rate=0.10`、`user.level=2` 白纸黑字。

**一个必须知道的细节**：



```
httpReq, _ := http.NewRequestWithContext(ctx, ...)   // 必须带 ctx
```

如果写成 `http.NewRequest`（没有 ctx），otelhttp 的 Transport 拿不到当前 span，会把这次调用变成一条**全新的、孤立的 trace** —— 表现就是 "网关有 trace、订单服务也有 trace，但点不进去，两条对不上"。这是 Go 接 OTel 最高频的错误。

### 2.2 order-service（Java）：零代码埋点

**这个服务一行埋点代码都没写。** 全部靠 Dockerfile 里的启动参数：



```
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS \
  -javaagent:/opt/otel/opentelemetry-javaagent.jar \
  -jar /app/app.jar"]
```

加上四个环境变量，Spring MVC、RestClient、Lettuce (Redis) 就全部有 span 了：



```
- name: OTEL_SERVICE_NAME
  value: "order-service"
- name: OTEL_EXPORTER_OTLP_ENDPOINT
  value: "http://otel-collector.monitoring.svc.cluster.local:4317"
- name: OTEL_EXPORTER_OTLP_PROTOCOL
  value: "grpc"
- name: OTEL_TRACES_EXPORTER
  value: "otlp"
# 这两个一定要设成 none（见 8.3 的解释）
- name: OTEL_METRICS_EXPORTER
  value: "none"
- name: OTEL_LOGS_EXPORTER
  value: "none"
```

**javaagent 的 jar 从哪来？** 不要从 GitHub releases 下（内网大概率不通）。在 `pom.xml` 里用 `maven-dependency-plugin` 在构建期从 Maven Central 拉到 `target/`，Dockerfile 再 COPY 进镜像：



```
<artifactItem>
  <groupId>io.opentelemetry.javaagent</groupId>
  <artifactId>opentelemetry-javaagent</artifactId>
  <version>2.10.0</version>
  <destFileName>opentelemetry-javaagent.jar</destFileName>
</artifactItem>
```

**手工埋点（可选，只加了一个注解）**：



```
@WithSpan("order.place")
public OrderResponse placeOrder(@SpanAttribute("order.user_id") String userId, ...)
```

注意 `@WithSpan` **必须配合 javaagent 才生效**。没有 agent 时注解被静默忽略 —— 不报错、不告警，很容易以为自己配错了。这是 Java 侧最容易踩的坑。

**日志与 trace 关联**：`logback-spring.xml` 里把 MDC 的 `trace_id` 打进每行日志：



```
2026-12-10 20:38:39.830 INFO [http-nio-8080-exec-3] [trace_id=08b237e4aa0b696b4e60f49d49b922ae span_id=cac8...] c.c.o.s.OrderService - order placed
```

有了这个，在 Loki 里 grep 一个 trace\_id 就能捞到三个服务各自打的日志。

### 2.3 payment-service（Python）：自动 + 手工

初始化是标准三段式（和 Go/Java 概念完全一样，只是语法不同）：



```
provider = TracerProvider(resource=Resource.create({"service.name": "payment-service", ...}))
provider.add_span_processor(BatchSpanProcessor(
    OTLPSpanExporter(endpoint=OTEL_ENDPOINT, insecure=True),
    schedule_delay_millis=2000))
trace.set_tracer_provider(provider)

FastAPIInstrumentor.instrument_app(app, excluded_urls="healthz,metrics")
```

`excluded_urls`**&#x20;这一行非常关键**：kubelet 每 10 秒探活一次 `/healthz`，不排除的话这些无意义请求会疯狂刷 trace，把真正的业务链路挤出列表。这是上线后最常见的 "trace 泛滥" 原因。

**手工 span 只用在 "银行调用" 上**，因为它是纯模拟的外部系统（没有真实 HTTP，自动埋点看不见它）：



```
with tracer.start_as_current_span("bank.gateway_call") as span:
    span.set_attribute("bank.name", "CORP-MOCK-BANK")
    span.set_attribute("bank.amount", req.amount)
    # 卡号绝不进属性：span 是不脱敏存储的，只留后四位
    span.set_attribute("bank.card_last4", "6222")

    await asyncio.sleep(latency_ms / 1000)

    if declined:
        span.set_attribute("bank.decline_reason", reason)      # 让原因可查
        span.set_status(Status(StatusCode.ERROR, reason))      # 让 span 标红
        return JSONResponse(status_code=402, content=body)
```

用 `await asyncio.sleep` 而不是 `time.sleep`：后者会阻塞事件循环，压测时所有请求串行，看起来像服务卡死。



***

## 3. 三种埋点范式对比（核心章节）

同样一条 "调用下游 HTTP" 的动作，三种语言分别怎么记录：

### 3.1 代码量对比



|           | Go                                 | Java                | Python                                           |
| --------- | ---------------------------------- | ------------------- | ------------------------------------------------ |
| 初始化       | \~40 行（`initTracer`）               | 0 行                 | \~25 行（`init_tracing`）                           |
| 入站 span   | `otelhttp.NewHandler(...)` 包一层     | 自动                  | `FastAPIInstrumentor` 一行                         |
| 出站 span   | `otelhttp.NewTransport` 包 client   | 自动                  | 自动                                               |
| 手工业务 span | `tracer.Start(ctx, "name")`        | `@WithSpan("name")` | `with tracer.start_as_current_span("name")`      |
| 加属性       | `span.SetAttributes(...)`          | `@SpanAttribute`    | `span.set_attribute(...)`                        |
| 错误标记      | `span.SetStatus(codes.Error, msg)` | 状态码自动 + 手工补         | `span.set_status(Status(StatusCode.ERROR, msg))` |

### 3.2 概念映射（值得背下来）



| OTel 概念        | Go                                     | Java                            | Python                   |
| -------------- | -------------------------------------- | ------------------------------- | ------------------------ |
| TracerProvider | `sdktrace.NewTracerProvider`           | `OpenTelemetrySdk.builder()`    | `TracerProvider()`       |
| Exporter       | `otlptracegrpc.New`                    | javaagent 自动配                   | `OTLPSpanExporter`       |
| Resource       | `resource.New(WithAttributes...)`      | `OTEL_RESOURCE_ATTRIBUTES` 环境变量 | `Resource.create({...})` |
| Sampler        | `WithSampler(ParentBased(...))`        | `OTEL_TRACES_SAMPLER` 环境变量      | `Sampler` 参数             |
| 传播器            | `SetTextMapPropagator(TraceContext{})` | javaagent 默认 W3C                | 默认 W3C                   |

**记住这张表，换任何语言都能在 10 分钟内接上。**

### 3.3 三种方式各自的坑



| 方式         | 最大的坑                                             | 症状               |
| ---------- | ------------------------------------------------ | ---------------- |
| Go 手工      | 用了 `http.NewRequest` 而不是 `NewRequestWithContext` | 下游是独立 trace，链路断开 |
| Java agent | 没加 `-javaagent` 却写了 `@WithSpan`                  | 注解静默失效，没报错       |
| Python 自动  | SDK 与 instrumentation 版本不匹配                      | 装了但完全不出 span     |
| 三者共通       | endpoint 格式不一致                                   | 见 8.2            |



***

## 4. 从零部署（完整命令）

### 4.1 前置检查



```
kubectl get ns tracing                     # Jaeger 已装
kubectl -n monitoring get ds otel-collector # Collector 在跑
kubectl get svc -A | grep -w 30081          # NodePort 没被占
```

预期：`tracing` 存在、`otel-collector` 1/1、`30081` 无输出（空闲）。

> **本集群的坑**
>
> ：
>
> `30080`
>
>  已被 
>
> `argocd-server`
>
>  占用，
>
> `30082/30087/30088/30089`
>
>  也被占。所以本文用 
>
> `30081`
>
> 。装之前务必确认。

### 4.2 构建并推送三个镜像



```
cd /root/gw-apps/otel-demo

# ① Go（最快，约 60 秒；镜像 22MB）
cd api-gateway
podman build --network host -t 192.168.200.12:30090/library/otel-demo-api-gateway:1.0.0 .
cd ..

# ② Python（约 90 秒；镜像 167MB）
cd payment-service
podman build --network host -t 192.168.200.12:30090/library/otel-demo-payment-service:1.0.0 .
cd ..

# ③ Java（最慢，3~6 分钟；镜像 273MB）
cd order-service
podman build --network host -t 192.168.200.12:30090/library/otel-demo-order-service:1.0.0 .
cd ..

# 推送
PW=$(kubectl -n harbor get secret harbor-core -o jsonpath='{.data.HARBOR_ADMIN_PASSWORD}' | base64 -d)
echo "$PW" | podman login 192.168.200.12:30090 -u admin --password-stdin --tls-verify=false
for s in api-gateway payment-service order-service; do
  podman push --tls-verify=false 192.168.200.12:30090/library/otel-demo-$s:1.0.0
done
```

实测镜像大小：



```
192.168.200.12:30090/library/otel-demo-api-gateway:1.0.0       22.3 MB   ← Go 静态二进制
192.168.200.12:30090/library/otel-demo-payment-service:1.0.0    167 MB   ← Python + 依赖
192.168.200.12:30090/library/otel-demo-order-service:1.0.0      273 MB   ← JRE + jar + agent
```

> `--network host`
>
>  是必需的。podman 默认的 rootless 网络拉 Maven/PyPI 依赖容易因为 DNS 或 MTU 卡住，加 host 网络最稳。

### 4.3 部署



```
kubectl apply -f /root/gw-apps/otel-demo/k8s/
kubectl -n otel-demo rollout status deploy/redis deploy/payment-service \
  deploy/order-service deploy/api-gateway --timeout=300s
kubectl -n otel-demo get pod -o wide
```

预期输出：



```
NAME                              READY   STATUS    RESTARTS   AGE
api-gateway-69485f56ff-xgsvm      1/1     Running   0          31s
order-service-565675565d-ppmlp    1/1     Running   0          31s
payment-service-575bb7644-822h8   1/1     Running   0          32s
redis-9fd466765-r8ws8             1/1     Running   0          32s
```

Java 那个 Pod 会因为 `startupProbe` 等 15\~25 秒才 Ready，`rollout status` 会显示 `Waiting for deployment "order-service" rollout to finish`，**这是正常的，不是卡住**。

### 4.4 第一次验证



```
# 网关自己活着
curl -s http://127.0.0.1:30081/healthz
# {"service":"api-gateway","status":"ok"}

# 真实下一单
curl -s -X POST http://127.0.0.1:30081/api/checkout \
  -H "Content-Type: application/json" \
  -d '{"user_id":"u-smoke-001","sku":"SKU-A100","quantity":3,"price":499.0}'
```

预期：



```
{"order_id":"ORD-1796906259571-2831","status":"PAID","amount":1347.3,
 "discount":149.70000000000002,
 "trace_id":"21cdf176b2ba0697a6659d332cfecf64","elapsed_ms":1588}
```

**响应里带&#x20;**`trace_id`**&#x20;是刻意设计的**。真实场景里客服报障会带这个 id，运维直接粘到 Jaeger 搜索框就能定位整条链路，不用问 "你几点操作的"。

金额核对：`499 × 3 - 149.7 = 1347.3` ✓（quantity=3 命中 5% 折扣档 + 会员等级加成）



***

## 5. 验证：从一次下单看到 14 个 span

### 5.1 用 trace\_id 直查



```
TID=21cdf176b2ba0697a6659d332cfecf64
curl -s "http://127.0.0.1:30686/api/traces/$TID" | \
  jq -r '.data[0] | "spans=\(.spans|length) services=\(([.processes[].serviceName]|unique|join(",")))"'
```

预期：



```
spans=14 services=api-gateway,order-service,payment-service
```

**三个服务出现在同一条 trace 里 —— 这就是跨语言链路打通了。**

### 5.2 看清每一层的耗时和父子关系



```
TID=21cdf176b2ba0697a6659d332cfecf64
curl -s "http://127.0.0.1:30686/api/traces/$TID" | jq -r '
  .data[0] | .processes as $m | .spans | sort_by(.startTime)[] |
  "\($m[.processID].serviceName)\t\(.operationName)\t\(.duration/1000|floor)ms\tsid=\(.spanID[0:6])\tparent=\((.references[0].spanID // "ROOT")[0:6])"
'
```

实测输出（这就是完整调用树）：



```
api-gateway      POST /api/checkout          1588ms  sid=85b48c  parent=ROOT
api-gateway      HTTP POST                   1587ms  sid=293cea  parent=85b48c
api-gateway      gateway.calc_discount          0ms  sid=57d0fb  parent=85b48c
order-service    POST /orders                1585ms  sid=12ded9  parent=293cea
order-service    order.place                 1493ms  sid=edee13  parent=12ded9
order-service    GET (redis 幂等查询)            1ms  sid=606460  parent=edee13
order-service    POST (调支付)                185ms  sid=0f9a8f  parent=edee13
payment-service  POST /charge                 169ms  sid=f8518b  parent=0f9a8f
payment-service  POST /charge http receive      3ms  sid=a41216  parent=f8518b
payment-service  bank.gateway_call            162ms  sid=0ad69d  parent=f8518b
payment-service  POST /charge http send          0ms  sid=133b07  parent=f8518b
order-service    SETEX (写订单)                  1ms  sid=6531a6  parent=edee13
order-service    SETEX (写幂等键)                 0ms  sid=68def8  parent=edee13
```

**怎么读这张表**：



* `parent` 列就是调用栈。`api-gateway POST /api/checkout` 是根（ROOT），它下面挂着 `HTTP POST` 和 `calc_discount` 两个子 span

* `HTTP POST` 耗时 1587ms，它的子 span `order-service POST /orders` 占 1585ms → **说明网关自己没有额外开销，时间全在下游**

* `order.place` 1493ms 里，`POST (调支付)` 只占 185ms，Redis 各 1ms → **剩下 1300ms 花在 Java 自己的业务逻辑和 JIT 预热上**（首单现象，见 5.3）

* `bank.gateway_call` 162ms 占了支付服务 169ms 里的绝大部分 → 真正的瓶颈是外部银行接口

这就是分布式追踪的价值：**一眼看出时间花在哪一层，不用猜。**

> `references[0].spanID`
>
>  这个字段名值得记住。Jaeger v1 API 返回的 span 用 
>
> `references`
>
>  数组表示父引用，
>
> **不是**
>
>  
>
> `parentSpanID`
>
> 。写 jq 脚本时用错字段会得到全部 
>
> `ROOT`
>
>  的假象（这个坑本次踩过）。

### 5.3 首单 1588ms 是异常值，别被吓到

第一次请求的 `elapsed_ms=1588` 明显偏高，原因有三个叠加：



1. JVM 冷启动，JIT 还没编译热点代码

2. Lettuce 首次建立 Redis 连接（TCP 握手 + AUTH）

3. Go 的 HTTP 连接池首次建连

压测跑到稳定后是 **P50 135ms**（见 5.4）。**所以在做性能基线时，一定要丢弃前 N 个请求**，否则基线会被冷启动污染。

### 5.4 压测：拿到真实分布



```
cd /root/gw-apps/otel-demo/loadgen
python3 load.py --url http://127.0.0.1:30081 --count 150 --concurrency 6
```

实测输出：



```
target=http://127.0.0.1:30081 count=150 concurrency=6
==============================================================
耗时          : 3.4s   QPS≈44.4
总请求        : 150
200 成功      : 135  (90.0%)
402 拒付      : 12  (8.0%)
409 库存不足  : 0
400 参数错误  : 3
5xx 服务错误  : 0  <-- 必须是 0
网络错误      : 0  <-- 必须是 0
--------------------------------------------------------------
延迟 P50      : 135 ms
延迟 P95      : 212 ms
延迟 P99      : 235 ms
延迟 max      : 248 ms
```

**这组数字怎么解读**：



* `402 拒付 8%`：代码里 `DECLINE_RATE=0.10`，150 × 10% = 15，实测 12，符合二项分布的正常波动

* `400 参数错误 3`：压测脚本故意有 3% 概率发非法 SKU，用来**刻意制造错误样本**给 Jaeger 看

* `5xx = 0`：说明链路健康，**业务失败（402）和系统故障（5xx）在统计上必须分开**

* `P99 235ms` 与 `bank` 的 20\~200ms 随机延迟 + 各层开销吻合，没有异常长尾

> **压测脚本的关键设计**
>
> ：每次请求都生成
>
> **随机 user_id**
>
> 。因为 
>
> `order-service`
>
>  有 5 分钟幂等缓存（key = user_id + sku），如果 user_id 固定，从第二次开始全部命中缓存，根本走不到 
>
> `payment-service`
>
> ，
>
> **链路会缩成 2 层**
>
> 。那样压出来的 trace 是假的，看不出任何跨服务调用。这个细节写在 
>
> `load.py`
>
>  的注释里了。

### 5.5 数据量确认



```
B=http://127.0.0.1:30686
A=$(date -u -d "-3 hours" +%Y-%m-%dT%H:%M:%SZ)
Z=$(date -u -d "+10 min" +%Y-%m-%dT%H:%M:%SZ)

for s in api-gateway order-service payment-service; do
  printf "%-18s traces=" $s
  curl -s "$B/api/v3/traces?query.service_name=$s&query.start_time_min=$A&query.start_time_max=$Z&query.num_traces=200" \
    | jq -r '.result.resourceSpans | length'
done
```

实测：



```
api-gateway        traces=587
order-service      traces=577
payment-service    traces=444
```

`payment-service` 比前两个少，原因很合理：**拒付和参数错误的请求根本到不了支付服务**。这个差值本身就是一条有用的信号 —— 如果某天 `payment` 的 trace 数突然逼近 `order`，说明拒付率下降了（或者重试逻辑出问题了）。

> ⚠️ 
>
> **注意这个接口的返回结构**
>
> ：
>
> `/api/v3/traces`
>
>  返回的是 
>
> **OTLP JSON**
>
> （
>
> `{"result":{"resourceSpans":[...]}}`
>
> ），不是 v1 的 
>
> `{"data":[...]}`
>
> 。用 
>
> `.data | length`
>
>  会得到 0，看起来像 "没数据"，其实数据都在。这个坑见 8.4。



***

## 6. Jaeger UI 实操

打开 `https://jaeger.corp.local` 或 `http://192.168.200.12:30686`。

### 6.1 搜索与结果列表

选 `Service = api-gateway` → `Lookback = Last 3 hours` → **Find Traces**。



![搜索结果](../images/otel-demo-search.png)

这张图里有四个值得注意的地方：



1. **左上&#x20;**`Service (8)` —— 括号里是当前库里的服务数。除了我们的三个，还有 `jaeger`（自身监控）、`mysql`/`redis`（其他来源）等

2. **顶部散点图** —— 横轴时间、纵轴耗时。**两个红点**就是出错的请求，其余青色点是正常的。点越靠上越慢

3. **Services 列色块** —— 每条 trace 显示 `api-gateway (3) | order-service (6) | payment-service (5)`，括号内是该服务贡献的 span 数。**三种颜色一眼看出跨了三个服务**

4. **第 12 行红框标着&#x20;**`6` —— 这条 trace 里有 6 个 error span，整行服务标签都变红

`Spans`**&#x20;列全是 14，只有红框那条是 12** —— 差的 2 个正是写 Redis 的 `SETEX`。因为拒付后代码直接抛异常，不会落库。**这个数字差异本身就是业务逻辑的指纹。**

### 6.2 正常链路：14 个 span 的瀑布图

点任意一行进去。



![trace 瀑布图](../images/otel-demo-trace-detail.png)

顶部一行关键信息：



```
Trace Start  December 10 2026, 20:37:38.296
Duration     1.6s
Services     3
Depth        7
Total Spans  14
```

左侧树形结构（缩进 = 层级），右侧是对应的瀑布条形，**颜色按服务区分**：



| 颜色 | 服务              | 语言     |
| -- | --------------- | ------ |
| 蓝色 | api-gateway     | Go     |
| 橙色 | order-service   | Java   |
| 紫色 | payment-service | Python |
| 绿色 | redis           | —      |

读法要点：



* 每行右边的时间是**该 span 自己的耗时**，不是累计值

* 父 span 的时间段**包住**子 span，条形的空白部分 = 该服务自身处理时间（不含下游）

* 从上往下就是故障定位路径：1.6s 里 1.58s 在 order-service，其中 162ms 又花在银行调用

### 6.3 span 详情：手工埋点的属性

点 `bank.gateway_call` 这一行的**名字**（不是条形）。



![span 详情](../images/otel-demo-span-detail.png)

三个区块：



* **Attributes**（本 span 自己带的标签）

  `bank.amount=1347.3` `bank.approved=true` `bank.card_last4=6222` `bank.currency=CNY` `bank.latency_ms=161.1` `bank.name=CORP-MOCK-BANK`

  —— 这些全是 `app.py` 里 `span.set_attribute(...)` 手工加的

* **Resource**（进程级标签）

  `service.name=payment-service` `service.namespace=otel-demo` `deployment.environment=prod` `telemetry.sdk.language=python`

  —— `telemetry.sdk.language` 直接告诉你这条 span 是哪门语言产生的

* **SpanID + Copy** —— 跨系统对账时用

**这一屏就是 "为什么要手工埋点" 的答案**：自动埋点只知道 "调了一次 bank 接口，花了 162ms"；手工埋点告诉你 "金额 1347.3、卡号后四位 6222、银行自己处理了 161ms"。**出问题时差的是后面这些信息。**



***

## 7. 故障定位实战：一次 402 拒付

这是整篇最有价值的部分 ——**假装自己是个不知道代码逻辑的运维，只看 Jaeger 定位问题**。

### 7.1 从现象出发

用户报障："下单失败，提示支付被拒。"

拿到他给的 `trace_id`，或直接在 Jaeger 里按 `Errors` 排序找。

### 7.2 看整体形状

错误 trace `08b237e4aa0b696b4e60f49d49b922ae`：



![402 错误 trace](../images/otel-demo-trace-error.png)

对比正常那条，能立刻看到三处差异：



|               | 正常                | 拒付         |
| ------------- | ----------------- | ---------- |
| Duration      | 1.6s（首单）/ \~200ms | **30.7ms** |
| Total Spans   | 14                | **12**     |
| Redis `SETEX` | 2 个               | **0 个**    |
| span 颜色       | 蓝 / 橙 / 紫         | **全部标红**   |

**Duration 只有 30.7ms，比正常快了 6 倍** —— 这个 "异常的快" 本身就是强信号：请求在中间某处**提前退出了**。

**少了两条&#x20;**`SETEX` —— 说明代码走到了 "写库" 之前就抛异常了。

### 7.3 找到红点的起点

错误是从哪一层开始红的？从下往上看：



```
payment-service  bank.gateway_call              ← 红圈从这里开始
payment-service  POST /charge       402
order-service    POST /orders       402
api-gateway      HTTP POST          402
api-gateway      POST /api/checkout 402
```

**最下面那个红点是&#x20;**`bank.gateway_call` —— 问题出在支付服务调用银行的那一步，然后 402 状态码逐层往上传播，每一层都忠实地记录下来。

这就回答了 "是我们的代码坏了还是外部系统拒了"：**是银行拒的，我们的代码只是如实透传**。

### 7.4 读出真正的原因

点开 `bank.gateway_call`：



![错误 span 详情](../images/otel-demo-span-error.png)

Attributes 里赫然写着：



```
bank.amount = 386.74
bank.card_last4 = 6222
bank.currency = CNY
bank.decline_reason = card_expired      ← 答案
bank.latency_ms = 20.23
bank.name = CORP-MOCK-BANK
```

`bank.decline_reason=card_expired` —— 卡过期了。

整个过程**没有登录服务器、没有 grep 日志、没有问开发**。从 "用户报障" 到 "卡过期" 用了 30 秒。

这就是文档开头说的 "从 'Jaeger 装了没 ' 变成 ' 这个接口为什么失败 '"。

### 7.5 反面教材：只打日志会怎样

如果没有这套埋点，同样的排查要这么做：



```
# 1. 问用户具体什么时间下的单
# 2. 去 Loki 查那个时间段的日志，三个服务分别 grep
kubectl -n otel-demo logs deploy/api-gateway --since=1h | grep -i error
kubectl -n otel-demo logs deploy/order-service --since=1h | grep -i "declined"
kubectl -n otel-demo logs deploy/payment-service --since=1h | grep -i "decline"
# 3. 靠时间戳人工对齐三条日志
# 4. 如果用户的请求恰好没打日志，或者日志被轮转掉了 → 查不出来
```

有 trace\_id 之后，第 2 步能变成**一次精确查询**（前提是日志里带了 trace\_id，见 2.2 的 logback 配置）。



***

## 8. 踩过的 9 个坑

全部是本次真实遇到并修掉的，不是网上抄的。

### 8.1 Go：`declared and not used: ctx`



```
./main.go:325:2: declared and not used: ctx
```

**原因**：为了在函数内 "重新赋值" context，写成了



```
ctx, span := tracer.Start(ctx, "gateway.calc_discount")
```

Go 里 `:=` 会创建新变量，`ctx` 之后没再用 → 编译报错。

**修法**：



```
_, span := tracer.Start(ctx, "gateway.calc_discount")
```

需要继续往下传 ctx 时，才用 `ctx, span := ...` 并把 ctx 传给下游（比如 `NextRequestWithContext`）。

### 8.2 endpoint 格式三种语言不一致



```
Go     : otel-collector.monitoring.svc.cluster.local:4317      ← 不要 http://
Python : http://otel-collector.monitoring.svc.cluster.local:4317  ← 要 http://
Java   : http://otel-collector.monitoring.svc.cluster.local:4317  ← 要 http://
```

**原因**：Go 的 `otlptracegrpc.WithEndpoint()` 要的是 `host:port`，带 scheme 会报：



```
too many colons in address
```

Python 的 `OTLPSpanExporter(endpoint=...)` 接受完整 URL。

**这是三语言混用时最容易搞错的一个细节**，改了一处忘了另一处，症状是某一个服务完全没有 trace。

### 8.3 Java 指标被重复上报（配置层面必改）

`OTEL_METRICS_EXPORTER` 默认值是 `otlp`。不改成 `none` 的话：



* javaagent 会把 JVM 指标（GC、堆、线程数）也通过 OTLP 推给 Collector

* 而这套环境已经有 Prometheus 在抓了

* 结果就是 **Collector 里多出一堆没人看的指标，Prometheus 里还有一份重复的**

同理 `OTEL_LOGS_EXPORTER` 默认也可能是 `otlp`，而日志已经走 Loki 了。

**接入任何新服务时，这两个都要显式设成&#x20;**`none`，除非你就是想用 OTLP 统一收。

### 8.4 Jaeger v2 的 API 和 v1 完全不同（四个具体差异）

这四个都在本次调试中实际撞到：

**①&#x20;**`/api/traces?service=xxx`**（v1 搜索）直接 404**



```
$ curl -s "$B/api/traces?service=payment-service&limit=2"
404 page not found
```

v2 只保留了 `/api/traces/<traceID>` 这个 "按 id 取" 的接口，**搜索必须走&#x20;**`/api/v3/traces`。

**②&#x20;**`/api/v3/traces`**&#x20;返回的是 OTLP JSON，不是 v1 的&#x20;**`data`**&#x20;数组**



```
{"result":{"resourceSpans":[{"resource":{"attributes":[...]},
                            "scopeSpans":[{"scope":{...},"spans":[...]}]}]}}
```

所以统计条数要用：



```
jq '.result.resourceSpans | length'
```

用 `.data | length` 会得到 `null` → 看起来像 "查不到数据"，实际数据都在。**这个坑会让人误判成 "链路没打通"**。

**③ v3 的过滤参数是&#x20;**`query.tags=key=value`



```
# 查 HTTP 402 的 trace
curl -s "$B/api/v3/traces?query.service_name=order-service\
&query.start_time_min=$A&query.start_time_max=$Z\
&query.num_traces=10&query.tags=http.status_code=402"

# 查有错误的 trace
...&query.tags=error=true
```

**④ 直接后果：Grafana 11.3 内置的 Jaeger 数据源用不了**

Grafana 的 Jaeger 插件是照着 **v1 协议**写的（官方文档说它在 12.2 及之前 "continues to work as before"）。把它指向 Jaeger v2.23，表现是：

```
# 数据源健康检查
$ curl -u admin:$GPW http://<grafana>:3000/api/datasources/uid/jaeger-main/health
{"message":"Plugin unavailable","statusCode":500}

# 代理查询
$ curl -u admin:$GPW http://<grafana>:3000/api/datasources/proxy/uid/jaeger-main/api/services
404 page not found
```

注意 `Plugin unavailable` 这个报错有迷惑性——插件文件其实在（`/usr/share/grafana/public/app/plugins/datasource/jaeger/` 目录存在），是**后端拿不到数据**才回这个话。别去查 "插件是不是被裁剪了"，白费功夫。

正确的排查顺序是：先 `curl 数据源地址/api/services`，看到 404 就说明是协议不兼容，不是 Grafana 的问题。

> v2.24 起连 `/api/traces/{id}` 和 `POST /api/transform` 也删了，届时 Grafana 这条路会彻底断。所以别指望等 Grafana 修，**要双向互跳就得换 Tempo**（已经这么做了，见 10.3.4）。

### 8.5 按 tags 查到的 trace 可能不是你要的那条

用 `query.tags=error=true` 查 `order-service` 的 402，拿到的第一条 trace 竟然是 **Services=1 / Depth=1 / Total Spans=1** 的孤立 span。

**原因**：tags 是 "span 级别" 的过滤，一条 trace 里任一 span 命中就会返回整条 trace。而库里还混着之前用 `curl` 灌进去的验证数据（`jaeger-verify`、`otel-wire-test`），它们的 span 也带 `error` 标签。

**实用做法**：拿到候选 traceId 后，**用&#x20;**`/api/traces/<id>`**&#x20;复核 span 数和服务数**，再决定要不要用它做分析：



```
for t in $IDS; do
  R=$(curl -s "$B/api/traces/$t")
  n=$(echo "$R" | jq -r '.data[0].spans|length')
  code=$(echo "$R" | jq -r '[.data[0].spans[] | select(.operationName=="POST /api/checkout")
           | .tags[] | select(.key=="http.status_code") | .value] | .[0]')
  echo "$t spans=$n gw_status=$code"
done
```

**拒付的 trace 一定是 12 个 span、**`gw_status=402`。按这个特征筛，一次就中。

### 8.6 NodePort 30080 被占用



```
The Service "api-gateway" is invalid: spec.ports[0].nodePort:
Invalid value: 30080: provided port is already allocated
```

**原因**：`argocd-server` 用了 `80:30080`。本集群 30079\~30089 段基本被占满（30082 argocd-zh-proxy、30087 keycloak、30088/30089 jenkins）。

**改法**：换 `30081`。**注意 apply 失败时 Deployment 已经建好了，只有 Service 失败**，所以集群内访问 `api-gateway:8080` 也不通。不要以为 Pod Running 就没事。

### 8.7 Windows 上传的 CRLF 会毁掉构建

从 Windows 传到 Linux 的 `.go / Dockerfile / .sh` 带着 `\r`。Dockerfile 里续行 `\` 后面跟 `\r` 会导致命令拼接错误，报的错五花八门（如 `RUN ...: not found`）。

**必须**：



```
find /root/gw-apps/otel-demo -type f -print0 | xargs -0 sed -i 's/\r$//'
```

验证：



```
file api-gateway/main.go
# 正常: "Unicode text, UTF-8 text"
# 有问题: "with CRLF line terminators"
```

> 顺带一个误判：用 
>
> `grep -lU $'\r'`
>
>  检查 CRLF 时，在 PowerShell 传参经过多层转义后会变成匹配字面量 
>
> `\r`
>
> ，
>
> **所有文件都 "命中"**
>
> ，得出全部有 CRLF 的错误结论。
>
> **用&#x20;**
>
> `file`
>
> **&#x20;判断更可靠。**

### 8.8 压测时链路 "变浅"（最隐蔽的一个）

第一版压测脚本固定用 `user_id=demo-user`。结果是：150 次请求，只有第一次有 14 个 span，**后面 149 次全是 8 个 span，一条 trace 到 Redis 就结束了**。

**原因**：`order-service` 有 5 分钟幂等缓存（`idem:user_id:sku`）。同一用户重复下单会命中缓存直接返回，**根本不会调支付服务**。

**修法**：压测每次生成随机 user\_id。改完之后才是稳定的 14 span。

**这条经验可以推广**：做 trace 演示 / 教学时，**任何缓存、幂等、短路逻辑都会让链路变浅**，必须用多样化的输入把每条分支都走到。

### 8.9 jq 不支持 `\x09` 转义



```
jq: error: Invalid escape at line 1, column 4 (while parsing '"\x"')
```

想输出制表符分隔，写了 `"...\x09..."`。jq 只支持 `\t`、`\n`、`\uXXXX`，**不支持&#x20;**`\xNN`。改成 `\t` 即可。



***

## 9. 关键配置速查表

### 9.1 三个服务的环境变量



| 变量                            | api-gateway              | order-service                     | payment-service                 | 说明             |
| ----------------------------- | ------------------------ | --------------------------------- | ------------------------------- | -------------- |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | `otel-collector...:4317` | `http://otel-collector...:4317`   | `http://otel-collector...:4317` | **格式不同！见 8.2** |
| `OTEL_SERVICE_NAME`           | 代码内写死                    | 必填                                | 代码内写死                           | Java 靠它        |
| `OTEL_TRACES_EXPORTER`        | —                        | `otlp`                            | —                               | Java 必填        |
| `OTEL_METRICS_EXPORTER`       | —                        | `none`                            | —                               | 见 8.3          |
| `OTEL_LOGS_EXPORTER`          | —                        | `none`                            | —                               | 见 8.3          |
| `OTEL_RESOURCE_ATTRIBUTES`    | —                        | `deployment.environment=prod,...` | —                               | 补资源标签          |
| `OTEL_TRACES_SAMPLER`         | —                        | `parentbased_always_on`           | —                               | demo 全采        |

### 9.2 常用接口



| 用途                  | 命令                                                                                                               |
| ------------------- | ---------------------------------------------------------------------------------------------------------------- |
| 网关健康                | `curl 127.0.0.1:30081/healthz`                                                                                   |
| 商品列表（不调下游，单层 trace） | `curl 127.0.0.1:30081/api/products`                                                                              |
| 下单                  | `POST 127.0.0.1:30081/api/checkout`，body 见 4.4                                                                   |
| 按 traceId 查完整链路     | `curl ":30686/api/traces/<32位hex>"`                                                                              |
| 按服务 + 时间窗查列表        | `curl ":30686/api/v3/traces?query.service_name=X&query.start_time_min=<RFC3339>&query.start_time_max=<RFC3339>"` |
| 按状态码过滤              | `...&query.tags=http.status_code=402`                                                                            |
| 按错误过滤               | `...&query.tags=error=true`                                                                                      |

### 9.3 压测参数建议



| 参数              | 建议值      | 原因                                     |
| --------------- | -------- | -------------------------------------- |
| `--count`       | 100\~300 | 太少在 Jaeger 里翻不到，太多 Badger 膨胀快          |
| `--concurrency` | 4\~8     | 单节点 CPU 已 92%，再高只会排队，QPS 不升反降（实测 44.4） |
| user\_id        | **随机**   | 避免命中幂等缓存（见 8.8）                        |
| 坏 SKU 比例        | 3%       | 制造 400 样本，让 Jaeger 里各种错误都有             |



***

## 10. 往生产走的下一步

这套 demo 已经是 "能跑通、能看懂" 的状态，但离生产还有几件事。

### 10.1 采样：全采在生产上是灾难

现在配置是 `parentbased_always_on`（全采），因为要看全量样本。生产上按每天百万请求算，Badger 几天就撑爆。

**正确做法**（两层采样）：



```
# 应用侧：头部采样 10%
OTEL_TRACES_SAMPLER=parentbased_traceidratio
OTEL_TRACES_SAMPLER_ARG=0.1
```



```
# Collector 侧：尾部采样，错误全留
processors:
  tail_sampling:
    decision_wait: 10s
    policies:
      - name: errors-policy
        type: status_code
        status_code: { status_codes: [ERROR] }
      - name: slow-policy
        type: latency
        latency: { threshold_ms: 500 }
      - name: baseline
        type: probabilistic
        probabilistic: { sampling_percentage: 5 }
```

尾部采样能保证 "**出错的请求 100% 留下来，正常的只留 5%**"—— 这才是运维真正需要的。

### 10.2 路径 2：应用直连 Jaeger（简单测试用）

你提到的第二种路径，改动只有一行 —— 把 endpoint 从 Collector 改成 Jaeger：



```
# 应用里改成
- name: OTEL_EXPORTER_OTLP_ENDPOINT
  value: "http://jaeger.tracing.svc.cluster.local:4317"    # Jaeger 原生支持 OTLP
```

**什么时候用**：



* 临时验证某个服务能不能产出 trace（跳过 Collector 排除中间环节）

* 只有一两个服务、不需要统一加工的极简场景

**为什么不推荐长期用**：



|                          | 走 Collector        | 直连 Jaeger    |
| ------------------------ | ------------------ | ------------ |
| 换后端（Tempo / 云厂商）         | 改 Collector 一处     | 所有应用全改       |
| 统一打 k8s 标签               | `k8sattributes` 自动 | 各自实现         |
| 限流 / 丢弃保护                | `memory_limiter`   | 无，Jaeger 被打挂 |
| 采样策略调整                   | Collector 侧热改      | 每个应用改配置重启    |
| 多后端分发（同时给 Jaeger + 分析平台） | 加一个 exporter 即可    | 做不到          |

**一句话：直连适合 "验一下"，Collector 适合 "上生产"。**

### 10.3 trace ↔ log 双向跳转：从"做不了"到打通

先给结论：

| 能力                                | 状态    | 说明                                              |
| --------------------------------- | ----- | ----------------------------------------------- |
| 日志里点 trace\_id → Grafana 的 trace 视图 | **可用** | Loki `derivedFields` 指向 `tempo-main`，三个服务实测通过     |
| trace 详情页点 span → 跳到该链路日志          | **可用** | Tempo 数据源的 `tracesToLogsV2`                    |
| Grafana 里查 trace                   | **可用** | Tempo 数据源（Jaeger v2 接不上，原因见 8.4 ④）              |
| Prometheus 抓 Jaeger / Tempo 自身指标  | **可用** | `job=jaeger`、`job=tempo`，两个 `up` 都是 1          |
| 服务拓扑图                             | **部分** | Tempo 的 nodeGraph 依赖 metrics\_generator，当前没开       |
| Istio 网格内链路                        | **未做** | `mesh.defaultProviders` 为空，打开后 sidecar 自动产生 span |

有一个因果关系要先讲清楚：**Grafana 里能看 trace，前提是有一个它能读的 trace 数据源**。Jaeger v2 不行，所以这一整套是靠后加的 Tempo 撑起来的；没有 Tempo，日志里的跳转只能落到 Jaeger UI 那个外部页面上。

下面四小节：日志→trace、让 Python 服务也带 trace\_id、抓 Jaeger 指标、部署 Tempo 打通反向。

#### 10.3.1 日志 → trace：让 trace\_id 变成可点的链接

在 Loki 数据源上配 `derivedFields`：正则从日志行里抠出 trace\_id，点一下就在 Grafana 里打开那条链路。

改 `monitoring/grafana-datasource` 这个 ConfigMap 的 `loki.yaml`：

```yaml
apiVersion: 1
datasources:
  - name: Loki
    uid: loki-main
    type: loki
    url: http://loki.monitoring.svc.cluster.local:3100
    jsonData:
      derivedFields:
        - name: trace_id
          matcherType: regex
          matcherRegex: '"trace_id":"([0-9a-f]{32})"'
          datasourceUid: tempo-main
          url: 'https://jaeger.corp.local/trace/$${__value.raw}'
          urlDisplayLabel: '查看链路'
        - name: trace_id_java
          matcherType: regex
          matcherRegex: 'trace_id=([0-9a-f]{32})'
          datasourceUid: tempo-main
          url: 'https://jaeger.corp.local/trace/$${__value.raw}'
          urlDisplayLabel: '查看链路'
```

三个要点：

**① 两条正则而不是一条**

三个服务日志格式不同，一条正则覆盖不了：

| 服务 | 日志格式 | 实际长相 |
|---|---|---|
| api-gateway（Go） | `slog` JSON | `"trace_id":"1c38cda5..."` |
| order-service（Java） | logback 模式串 | `[trace_id=1c38cda5... span_id=...]` |
| payment-service（Python） | 自定义 Formatter | `[trace_id=1c38cda5... span_id=...]` |

前一条带引号匹配 JSON，后一条不带引号匹配另外两家。同一行只显示第一个链接。

**② `$` 必须写成 `$$`**

provisioning 文件会走 Grafana 的**环境变量插值**。写单个 `$`，`${__value.raw}` 会被当变量替换成空串，url 最后变成 `https://jaeger.corp.local/trace/`——点开就是首页，看不出错。`$$` 才会还原成一个 `$`。

验证方法（不要猜，直接看生效值）：

```
$ curl -s -u admin:$GPW http://<grafana-clusterip>:3000/api/datasources/uid/loki-main \
    | python3 -c "import json,sys;print(json.load(sys.stdin)['jsonData']['derivedFields'][0]['url'])"
https://jaeger.corp.local/trace/${__value.raw}
```

看到的是单 `$` 才对。

**③ `datasourceUid` 决定"在哪儿打开"，不是可有可无的**

- 写了 `datasourceUid: tempo-main`：在 Grafana 内部打开 trace 视图，有瀑布图，还能从 span 再跳回日志
- 只写 `url` 不写 `datasourceUid`：新标签跳到 Jaeger UI 的外部页面，出了 Grafana，功能就断了
- 两个都写：Grafana 优先 `datasourceUid`，`url` 被忽略——留着只是方便手改配置时有个现成地址

这也解释了为什么在 Tempo 就位之前，这一项只能写成 url：当时没有一个 Grafana 能读的 trace 数据源，只能往外跳。

改完必须重启，provisioning 只在启动时读一次：

```
kubectl -n monitoring rollout restart deploy/grafana
kubectl -n monitoring rollout status deploy/grafana
```

> 顺带说明：`grafana-datasource` 这个 ConfigMap 是整个目录挂到 `/etc/grafana/provisioning/datasources` 的，所以**加一个 key 就等于加一个数据源**，不用改 Deployment 的 volumeMounts。反过来说，删数据源就把 key 删掉（或 patch 时传 `null`），别留个空文件在那儿。

#### 10.3.2 让 payment-service 的日志也带 trace\_id

配好 derivedFields，前两个服务能点，payment 点不动——它只有 uvicorn 的 access log，没有一条业务日志带 trace\_id。

Python 的 logging 不会自动带 tracing context，要补一个 filter：

```python
import logging
from opentelemetry import trace


class _TraceIdFilter(logging.Filter):
    def filter(self, record):
        ctx = trace.get_current_span().get_span_context()
        if ctx.is_valid:
            record.trace_id = format(ctx.trace_id, "032x")
            record.span_id = format(ctx.span_id, "016x")
        else:
            record.trace_id = record.span_id = "-"
        return True


_handler = logging.StreamHandler()
_handler.addFilter(_TraceIdFilter())
_handler.setFormatter(logging.Formatter(
    "%(asctime)s %(levelname)-5s [trace_id=%(trace_id)s span_id=%(span_id)s] [%(name)s] %(message)s",
    defaults={"trace_id": "-", "span_id": "-"},
))
logging.basicConfig(level=logging.INFO, handlers=[_handler])
```

两个容易踩的点：

- **filter 挂在 handler 上，不是 logger 上。** logger 上的 filter 只作用于"直接打到这个 logger"的记录，从子 logger `propagate` 上来的会被绕过。挂 handler 才能覆盖全部输出。
- **`defaults` 不能省。** 任何一条没经过 filter 的 record 都会让 formatter 抛 `KeyError`，日志直接丢。而且它顺带解决了启动期没有 span 的情况。

启动时没有活动 span，所以第一行是 `trace_id=-`，正常：

```
2026-12-10 13:36:59,807 INFO  [trace_id=- span_id=-] [payment-service] payment-service started, otel endpoint=http://otel-collector.monitoring.svc.cluster.local:4317 decline_rate=0.10
```

请求进来后：

```
2026-12-10 13:37:45,951 INFO  [trace_id=1c38cda58e658dd72dd2340b738eda0b span_id=b1b0bb83a9007c62] [payment-service] payment approved order_id=ORD-1796909865926-1046 charge_id=CHG-836C3C824A10 amount=429.30
```

同一次下单，三个服务的日志能按同一个 trace\_id 串起来（实测 `api-gateway` 1 条、`order-service` 2 条、`payment-service` 1 条）。

> **验证时的坑**：镜像换完、rollout 刚报完 `successfully rolled out`，旧 Pod 可能还在 Endpoints 里接最后几个请求，它的日志随 Pod 删除一起没了。这时候下单会看到"支付成功但 payment 日志里什么都没有"。等十几秒再发一单即可，别以为是镜像没生效。

#### 10.3.3 Prometheus 抓 Jaeger 自身指标

Jaeger 的 `8888` 端口暴露的就是 Prometheus 格式的 metrics，加一个 job：

```yaml
  - job_name: jaeger
    static_configs:
      - targets:
          - jaeger.tracing.svc.cluster.local:8888
        labels:
          cluster: corp-single-node
```

**这里有个坑：patch 完 ConfigMap 不能只 reload。**

```
$ kubectl -n monitoring patch cm prometheus-config --type merge -p @prom-patch.json
configmap/prometheus-config patched
$ curl -X POST http://<prometheus-clusterip>:9090/-/reload        # 返回 200，看着挺成功
$ kubectl -n monitoring exec deploy/prometheus -- \
    grep -c "job_name: jaeger" /etc/prometheus/prometheus.yml
0                                                                # ← 还是 0
```

ConfigMap 卷由 kubelet 异步同步，几秒钟内 Pod 里看到的还是旧文件。`/-/reload` 加载的就是这份旧文件，返回 200 但什么都没变。

**直接重启，别用 reload：**

```
kubectl -n monitoring rollout restart deploy/prometheus
kubectl -n monitoring rollout status deploy/prometheus
```

重启后立刻生效：

```
$ curl -s 'http://<prometheus-clusterip>:9090/api/v1/query?query=up{job="jaeger"}' \
    | python3 -c "import json,sys;print(json.load(sys.stdin)['data']['result'][0]['value'][1])"
1
```

抓到的三条关键指标，判读方法：

| 指标 | 含义 | 怎么看 |
|---|---|---|
| `otelcol_receiver_accepted_spans` | Collector 收到多少 span | 应随流量增长；不涨说明应用侧没在发 |
| `otelcol_exporter_sent_spans` | 成功写进 Jaeger 的 span 数 | 正常应与 accepted 基本相等 |
| `otelcol_exporter_send_failed_spans` | 写失败的 span 数 | 应为 0 或极小；持续增长说明存储出问题 |

实测 `otelcol_receiver_accepted_spans{receiver="otlp"} = 3485`，与 Jaeger 里的数据量对得上。

顺带一句：这个 job 抓到的是 **Collector 自身**的指标，不是 Jaeger 查询端的。因为本项目的 OTel Collector 是独立 DaemonSet，Jaeger 只做存储和查询；`8888` 是 Jaeger 的 admin 端口，暴露的是它自己进程内的指标（存储读写、查询延迟等）。

Tempo 也照这个套路加了一条 `job=tempo`（抓 `tempo.monitoring.svc.cluster.local:3200`，HTTP 口上就有 `/metrics`；9095 是内部 gRPC，抓了没东西）。实测两个 `up` 都是 1，`tempo_ingester_bytes_received_total` 随链路量增长。

#### 10.3.4 trace → log：部署 Tempo 并让 Collector 双写

到这里瓶颈很清楚了：Grafana 里"点 span 看日志"（`tracesToLogsV2`）的前提是 **Grafana 自己能把 trace 渲染出来**。Jaeger v2 这条路堵死，唯一的选择是 Tempo。

架构变成双写：

```
应用 --OTLP--> Collector --+--> Jaeger（历史数据 + 现有 UI + 日志里的旧链接）
                           +--> Tempo（Grafana 的 trace 视图）
```

应用侧一行代码都没改——这是当初"走 Collector 而不是应用直连"的实际回报：换后端、加后端只动一个配置文件。

**第一步：部署 Tempo 单体**

清单是 `manifests/monitoring/62-tempo.yaml`，核心三块：

```yaml
# 单体模式：distributor/ingester/querier/compactor 同进程，几百 MB 内存就能跑
target: all

# 入口：Collector 通过 OTLP gRPC 推进来
distributor:
  receivers:
    otlp:
      protocols:
        grpc:
          endpoint: 0.0.0.0:4317

# 本地盘存储
storage:
  trace:
    backend: local
    local:
      path: /var/tempo/traces
    wal:
      path: /var/tempo/wal

compactor:
  compaction:
    block_retention: 24h      # 只留一天，别把盘写满
```

三个容易踩的点：

- **镜像默认以 uid 10001 运行，而 hostPath 不会改属主**。不设 `runAsUser: 0` 会直接 permission denied，Pod 起不来。
- **部署策略必须是 `Recreate`**。local 存储 + 单副本，不能让两个进程同时写同一个 WAL。
- **`block_retention` 一定要显式写**。默认 14 天，演示环境几小时就能把盘写满。

验证：

```
$ kubectl -n monitoring get pod -l app=tempo
tempo-84f7889bb4-bdc2h   1/1   Running   0   34s

$ curl -s http://<tempo-clusterip>:3200/status | head -2
tempo, version 2.6.1 (branch: HEAD, revision: 24c5b553d)
```

**第二步：Collector 加第二个出口**

```yaml
exporters:
  # 原有出口，一个字段都不动
  otlp/jaeger:
    endpoint: jaeger.tracing.svc.cluster.local:4317
    tls:
      insecure: true

  # 新增
  otlp/tempo:
    endpoint: tempo.monitoring.svc.cluster.local:4317
    tls:
      insecure: true

service:
  pipelines:
    traces:
      receivers: [otlp]
      processors: [memory_limiter, k8sattributes, batch]
      exporters: [otlp/jaeger, otlp/tempo]      # 关键：两个出口都写
```

改完要 `kubectl -n monitoring rollout restart ds/otel-collector`，Collector 的配置也是启动时读的。

**第三步：Grafana 换成能读 trace 的数据源**

新增 `tempo.yaml`（和 `loki.yaml` 放同一个 ConfigMap）：

```yaml
apiVersion: 1
datasources:
  - name: Tempo
    uid: tempo-main
    type: tempo
    url: http://tempo.monitoring.svc.cluster.local:3200
    jsonData:
      tracesToLogsV2:
        datasourceUid: loki-main
        filterByTraceID: true
        filterBySpanID: false
        spanStartTimeShift: '-5m'
        spanEndTimeShift: '5m'
        tags:
          - key: 'service.name'
            value: 'service_name'
```

`tags` 这段是重点：把 OTel 的 `service.name` 映射到 Loki 的 `service_name`，不写的话 Grafana 不知道拿哪个 label 去筛日志。

同时**把 10.3.1 里 derivedField 的 `datasourceUid` 改成 `tempo-main`**，日志里的链接就从"跳出去到 Jaeger UI"变成"在 Grafana 里打开"。

**验证：同一条 trace 两个后端都有**

下单拿到 `3ad4b512ad72a79d6dea3fb1b3b8910e`：

```
$ curl http://<tempo-clusterip>:3200/api/traces/3ad4b512...     -> HTTP 200，14 个 span
$ curl http://10.97.226.212:16686/api/traces/3ad4b512...        -> HTTP 200（双写成功）

# 再经 Grafana 的 Tempo 数据源查一次，确认数据源真的可用
$ curl -u admin:$GPW http://<grafana>:3000/api/datasources/proxy/uid/tempo-main/api/traces/3ad4b512...
HTTP 200  20385 bytes  ->  14 个 span
```

trace → log 那一跳，Grafana 生成的 Loki 查询是 `{service_name="<服务>"} |= "<traceID>"`。模拟跑一遍：

```
api-gateway      命中 1 行
order-service    命中 2 行
payment-service  命中 1 行
```

三个服务全中，说明从这个点进去确实能看到日志。

**一个迷惑性很强的"报错"**

```
$ curl -u admin:$GPW http://<grafana>:3000/api/datasources/uid/tempo-main/health
{"message":"Method not implemented","statusCode":404,"plugin.notImplemented"}
```

这不是故障。Tempo 数据源插件没实现 health 端点，Grafana 就回 `notImplemented`。别去查 Service、查网络——直接发一条真实查询（上面那条 proxy 请求）比什么都准。

**资源**

Tempo 单体 requests `100m / 256Mi`，实测空跑约 60Mi。这次是把节点从 8 核扩到 16 核（requests 占用从 97% 降到 48%）之后才加的，8 核时确实塞得很勉强。

### 10.4 Grafana 服务拓扑图：让 Tempo 自己算 service graph

Tempo 里存的是 span，而 Grafana 的 **Service Graph / Node Graph** 面板读的是 **Prometheus 指标**。
两边要接上，得让 Tempo 把 span 实时聚合成指标再推给 Prometheus —— 这就是 `metrics_generator`。

改 `62-tempo.yaml` 的 `tempo-config`，加三块：

```yaml
metrics_generator:
  registry:
    external_labels:
      source: tempo
      cluster: corp-single-node
  storage:
    path: /var/tempo/generator/wal
    remote_write:
      - url: http://prometheus.monitoring.svc.cluster.local:9090/api/v1/write
        send_exemplars: true
  processor:
    service_graphs:
      dimensions: [http.method, http.status_code]
    span_metrics:
      dimensions: [http.method, http.status_code]

overrides:
  defaults:
    metrics_generator:
      processors: [service-graphs, span-metrics]
```

**三个必踩的坑，按发生概率排序**

1. **只写 `metrics_generator` 不写 `overrides`，一个指标都不会生成。**
   `metrics_generator` 只是"把组件跑起来"，真正决定跑哪些处理器的是 `overrides.defaults.metrics_generator.processors`。
   我第一次只配了上面那块，`/status/services` 里 `metrics-generator` 明明 Running，Prometheus 里却干净得像没装过。

2. **Prometheus 必须开 remote write 接收端**，默认是关的：

   ```bash
   kubectl -n monitoring patch deploy prometheus --type json -p '[
     {"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--web.enable-remote-write-receiver"}
   ]'
   ```

   注意 `containers[0]` 必须是 `prometheus`（第 2 个是 `thanos-sidecar`，加错容器等于没加）。

3. **Tempo 是 `strategy: Recreate`**，改完配置 `kubectl -n monitoring rollout restart deploy/tempo`，
   等新 Pod 起来再打流量。Grafana 同理 —— provisioning 的数据源只在启动时读一次。

**验证：Prometheus 里应当出现 `traces_` 前缀的一批指标**

```bash
curl -s "http://10.98.134.245:9090/api/v1/query?query=traces_service_graph_request_total" \
  | python3 -c 'import json,sys;[print(x["metric"].get("client"),"->",x["metric"].get("server")) for x in json.load(sys.stdin)["data"]["result"]]'
```

实测输出（8 条序列，打 6 单后等约 75 秒）：

```
user -> api-gateway
user -> api-gateway.otel-demo
api-gateway -> order-service
api-gateway.otel-demo -> order-service.otel-demo
order-service -> payment-service
order-service -> redis
order-service.otel-demo -> payment-service.otel-demo
user -> order-service
```

总共 13 个 `traces_*` 指标（`traces_service_graph_request_total`、`traces_spanmetrics_calls_total`、
`traces_spanmetrics_latency_bucket` 等）。有这批指标，Grafana 的拓扑图才有东西可画。

Grafana 数据源这边只要两行：

```yaml
# tempo.yaml
serviceMap:
  datasourceUid: prom-main   # 指到 Prometheus 数据源
nodeGraph:
  enabled: true              # 打开节点图
```

**Grafana 11.3 的现实：Tempo 原生 Service Graph 视图用不了**

先把我踩的坑说清楚，免得你也去撞。Grafana 11.3 内置的 Tempo 插件**不接受** `serviceMap` 查询类型：

```bash
curl -s -u admin:$GPW -X POST "http://$GIP:3000/api/ds/query" \
  -H "Content-Type: application/json" \
  -d '{"queries":[{"refId":"A","datasource":{"type":"tempo","uid":"tempo-main"},
       "queryType":"serviceMap"}],"from":"now-1h","to":"now"}'
# {"message":"unsupported query type: 'serviceMap'","statusCode":500}
```

`serviceGraphQuery` 也一样（HTTP 500、frames=0）。而同一套请求换成 `traceql` / `search` 都是 200 ——
说明数据源本身完全正常，只是这个版本没带 Service Graph 视图。原生拓扑图要 Grafana 12 之后。

**所以仓库里改成一个自建看板**：`manifests/monitoring/dashboards/otel-service-map.json`，
5 个面板全部走 Prometheus 的 `traces_*` 指标，不依赖 Tempo 的图能力：

| 面板 | 查询 |
|---|---|
| 服务调用关系（client → server，累计请求数），**表格** | `sum by (client, server, connection_type) (traces_service_graph_request_total)` |
| 服务间请求速率 | `sum by (client, server) (rate(traces_service_graph_request_total[$__rate_interval]))` |
| 服务间 P95 耗时（server 侧视角） | `histogram_quantile(0.95, sum by (le, client, server) (rate(traces_service_graph_request_server_seconds_bucket[$__rate_interval])))` |
| 各服务 span 速率 | `sum by (service) (rate(traces_spanmetrics_calls_total[$__rate_interval]))` |
| 服务间失败请求速率 | `sum by (client, server) (rate(traces_service_graph_request_failed_total[$__rate_interval]))` |

装载（看板靠 ConfigMap 注入，走 `grafana-dashboards` 那套 provisioning）：

```bash
kubectl -n monitoring create cm grafana-dashboards \
  --from-file=manifests/monitoring/dashboards/ --save-config=false --dry-run=client -o yaml \
  | kubectl -n monitoring replace -f -
```

> `--save-config=false` 不能省。这个 CM 里已有的 `1860-node-exporter-full.json` 就有 362629 字节，
> 再叠上 last-applied-configuration 注解会直接顶穿 262144 字节的上限，`replace` 报 invalid。
> 如果现场是用"取现有 CM → 加 data key → replace"的方式，记得脚本里把 `annotations` 和 `managedFields` pop 掉。

40 秒内（`updateIntervalSeconds: 30`）就能在 Grafana 的 Dashboards 里看到
`OpenTelemetry / 服务拓扑与链路`（uid `otel-service-map`）。

**表格里会出现两类节点**：`api-gateway`（应用自己的 span 算出来的）和 `api-gateway.otel-demo`（sidecar 的 span 算出来的）。
两者**不是重复**——前者是"应用认为自己调用了谁"，后者是"网卡上实际发生了什么"，出问题时经常只有其中一个能反映真相。

**如果你用的是 Grafana 12+**，直接 New panel → 可视化选 Node Graph → 数据源选 Tempo，
查询类型里就有 Service Graph 了，上面这套表格可以丢掉。

（想在 11.3 硬用 Node Graph，得把 `client`/`server` 用 `label_replace` 改写成面板认的 `source`/`target`。
这条路我试到一半没打通，不写没验证过的命令。）

---

### 10.5 Istio 网格内链路：让 sidecar 也上报 span

到这一步，链路里只有三个业务服务（14 个 span）。要让 Envoy sidecar 也进入同一条 trace，
一共四步，前两步是配置，后两步是两个非常隐蔽的坑。

**第 1 步：MeshConfig 打开总开关并注册 provider**

```yaml
# manifests/istio/00-istiooperator.yaml → spec.meshConfig
enableTracing: true            # ★ 1.22 之后默认 false，不写它 sidecar 永远不产 span
extensionProviders:
  - name: otel-tracing
    opentelemetry:
      service: otel-collector.monitoring.svc.cluster.local
      port: 4317
      resource_detectors:
        environment: {}
```

改完 `kubectl -n istio-system rollout restart deploy/istiod`。
`enableTracing` 影响的是 sidecar 的 bootstrap，**istiod 光热加载不够，必须重启**。

**第 2 步：建一条网格级 Telemetry**

```yaml
apiVersion: telemetry.istio.io/v1
kind: Telemetry
metadata:
  name: mesh-default
  namespace: istio-system     # root namespace + 无 selector = 全网格生效
spec:
  tracing:
    - providers:
        - name: otel-tracing  # 必须和 extensionProviders 里的名字一模一样
      randomSamplingPercentage: 100.0
```

**第 3 步：开注入并重建 Pod**

```bash
kubectl label ns otel-demo istio-injection=enabled --overwrite
kubectl -n otel-demo delete pod --all
# 约 27 秒后 4 个 Pod 全部 2/2 Running（多出来的是 istio-proxy）
```

之所以 `delete pod` 而不是 `rollout restart`：命名空间的注入标签只对**新建 Pod** 生效，
`rollout restart` 虽然也会重建，但和 ArgoCD 的 selfHeal 撞车时不好排查。

**第 4 步（真正的坑）：collector 的 4317 端口协议识别**

做完前三步，Pod 已经 2/2、`istioctl proxy-config listener` 里明明有
148 处 `envoy.tracers.opentelemetry`、采样率三个都是 100 —— 但 Tempo 里一条 sidecar span 都没有。

打开 Envoy 的 debug 日志才看到真相：

```bash
istioctl -n otel-demo proxy-config log deploy/api-gateway --level debug
# 打一单后
kubectl -n otel-demo logs deploy/api-gateway -c istio-proxy --tail=1500 | grep -i tracing
```

```
Number of exported spans: 3
OTLP trace export failed with status: Unavailable,
message: upstream connect error or disconnect/reset before headers.
reset reason: protocol error{upstream_reset_before_response_started{protocol_error}}
```

**span 生成了，但上报被协议错误打断。**

根因在 Service 的端口名：collector 的 4317 端口叫 `otlp-grpc`，**不以 `grpc` 开头**，
Istio 的协议自动识别匹配不到，默认按 HTTP/1.1 生成上游 cluster；
而 Envoy 的 OTel tracer 是用 **gRPC（HTTP/2）** 上报的，一握手就被 reset。

修法一行：

```yaml
# manifests/monitoring/60-otel-collector.yaml → Service
- {name: otlp-grpc, port: 4317, targetPort: 4317, appProtocol: grpc}
```

改完约 15 秒（等 xDS 推送到 sidecar），cluster 变成：

```
typedExtensionProtocolOptions:
  envoy.extensions.upstreams.http.v3.HttpProtocolOptions:
    explicitHttpConfig:
      http2ProtocolOptions: {}
```

再打单，sidecar span 立刻回来了。

> 为什么应用自己上报一直没事？因为应用的 OTLP 请求是被 sidecar 当**透明流量**转发的，
> 不依赖这条 cluster 的协议判断；只有 Envoy 自己的 tracer 会按 cluster 声明的协议发请求。

**验证：一条 trace 从 14 个 span 变成 19 个**

```bash
R=$(curl -s -X POST http://127.0.0.1:30081/api/checkout -H "Content-Type: application/json" \
  -d '{"user_id":"u-mesh","sku":"SKU-B200","quantity":1,"price":89.5}')
T=$(echo $R | python3 -c 'import json,sys;print(json.load(sys.stdin)["trace_id"])')
curl -s "http://<tempo-ip>:3200/api/traces/$T" | grep -o '"service.name".\{0,80\}'
```

实测（连续 3 单完全一致）：

```
总 19 span，其中 sidecar 5 个
  api-gateway                3
  api-gateway.otel-demo      2   ← sidecar：入站 server span + 调 order-service 的 client span
  order-service              6
  order-service.otel-demo    2
  payment-service            5
  payment-service.otel-demo  1   ← 只有入站，往下调 redis 是 TCP，不产生 HTTP span
```

三个关键点值得记住：

- **sidecar 和应用共享同一个 trace_id**，靠 W3C `traceparent` 传播，应用代码一行没改；
- 服务名是 `<app>.<namespace>` 格式，所以 Grafana 里会看到两套节点，用 `.otel-demo` 后缀区分"代理视角"和"应用视角"；
- 单笔耗时 63~183ms，比没注入前的 200ms 左右甚至更快 —— 之前那次 2069ms 是 Pod 刚重建的冷启动，不是 sidecar 的开销。

***

## 11. 附：验收清单

照着打勾，全过说明这套东西是好的。



* [ ] 三个镜像在 Harbor 里（`22.3MB / 167MB / 273MB`）

* [ ] `kubectl -n otel-demo get pod` 四个 Pod 全 `2/2 Running`（多出来的是 istio-proxy），RESTARTS 为 0

* [ ] `curl :30081/healthz` 返回 `{"service":"api-gateway","status":"ok"}`

* [ ] 下单返回 `status=PAID` 且带 `trace_id`

* [ ] 按该 trace\_id 查 Jaeger，`spans=19`（应用 14 + sidecar 5），`services` 里同时出现 `api-gateway`、`order-service`、`payment-service` 和三个 `.otel-demo` 结尾的代理服务名

* [ ] Jaeger UI 里能看到三种颜色（蓝 / 橙 / 紫）的瀑布图

* [ ] 点开 `bank.gateway_call` 能看到 `bank.*` 属性

* [ ] 压测 150 次，`5xx=0`、`网络错误=0`

* [ ] Jaeger 里能筛出 402 的 trace，且 Duration 明显偏短、少两条 `SETEX`

* [ ] 点开错误的 `bank.gateway_call` 能看到 `bank.decline_reason`

* [ ] `order-service` 的日志每行都带 `trace_id=`

* [ ] `payment-service` 的业务日志带 `trace_id=`（`payment approved order_id=...`）

* [ ] 在 Grafana Explore 里点日志的 `查看链路`，能直接打开这条 trace 的瀑布图

* [ ] 瀑布图里选中某个 span，`Logs for this span` 能跳到 Loki 并搜到日志（三个服务都命中）

* [ ] `up{job="jaeger"} == 1`，`otelcol_receiver_accepted_spans` 随流量增长

* [ ] `up{job="tempo"} == 1`，同一条 trace 在 Tempo 和 Jaeger 里都能查到（双写生效）

* [ ] Collector 的 `metrics` 管道没被打断（`system_/kube_` 指标仍在）

* [ ] Prometheus 里有 `traces_service_graph_request_total`，且包含 `api-gateway.otel-demo -> order-service.otel-demo` 这类 sidecar 之间的边

* [ ] `istioctl -n otel-demo proxy-config listener deploy/api-gateway -o json | grep -c opentelemetry` 结果大于 0（Envoy 侧确实拿到了 tracer 配置）

* [ ] `kubectl -n monitoring get svc otel-collector -o jsonpath='{.spec.ports[0].appProtocol}'` 返回 `grpc`（漏了它 sidecar span 会静默丢失）



***

## 12. 文件清单



```
apps/otel-demo/                    源码（21 个文件）
├── api-gateway/{main.go, go.mod, Dockerfile}
├── order-service/{pom.xml, Dockerfile, src/...}
├── payment-service/{app.py, requirements.txt, Dockerfile}
├── k8s/{00-namespace, 10-redis, 20-payment, 30-order, 40-gateway}.yaml
└── loadgen/load.py                压测脚本（集群内或节点上直接跑）

scripts/otel-demo/
├── shot_final.py   生成 搜索列表 / 正常瀑布 / span 详情 三张图
└── shot_err.py     生成 402 错误瀑布 / 错误 span 详情 两张图
                    （依赖 scripts/tools/cdp.py + headless Chrome，见下）

manifests/monitoring/
├── 30-prometheus.yaml            scrape job 含 jaeger:8888 与 tempo:3200；args 带 remote-write 接收
├── 51-grafana.yaml               数据源 loki.yaml / tempo.yaml / prometheus.yaml
├── 60-otel-collector.yaml        traces 双写：otlp/jaeger + otlp/tempo；Service 4317 带 appProtocol: grpc
└── 62-tempo.yaml                 Tempo 单体 + metrics_generator（服务图数据源）

manifests/istio/
├── 00-istiooperator.yaml         meshConfig：enableTracing + otel-tracing provider
└── 26-telemetry-tracing.yaml     mesh-default，100% 采样

docs/04-可观测与告警/
├── OpenTelemetry微服务实战.md      ← 本文
└── images/otel-demo-*.png          5 张实测截图
```

截图脚本的前置（写文档要用的时候）：



```
# 1. 起一个 headless Chrome，开 CDP 端口
& "C:\Program Files\Google\Chrome\Application\chrome.exe" `
  --headless=new --remote-debugging-port=9333 `
  --user-data-dir="$env:TEMP\cdp-otel" --window-size=1600,1000 `
  --ignore-certificate-errors about:blank

# 2. 跑脚本
python scripts\otel-demo\shot_final.py
python scripts\otel-demo\shot_err.py
```

> 点开 span 详情的写法值得记一下：目标元素是 
>
> `a.span-name`
>
> （不是整行）。
> 而且必须
>
> **派发&#x20;**
>
> `mousedown`
>
> **/**
>
> `mouseup`
>
> **/**
>
> `click`
>
> **&#x20;三个事件**
>
> ，
> 单纯 
>
> `.click()`
>
>  打不开 antd 的面板。这是 Jaeger UI（基于 antd）的真实行为。

服务器上的位置：



```
/root/gw-apps/otel-demo/          源码
/root/otel-demo.tgz               上传的打包文件
```