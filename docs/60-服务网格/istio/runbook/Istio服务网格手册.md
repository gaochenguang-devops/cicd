---
title: Istio 服务网格：原理、安装与使用手册
service: istio
type: runbook
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-11
---

# Istio 服务网格：原理、安装与使用手册

> 本手册面向"要把服务网格真正用起来"的运维/后端同学。分三部分：**第一部分讲原理与概念**（为什么需要、怎么运转、每个 CRD 到底管什么），**第二部分讲安装**（版本门禁、配置逐项解读、验证清单），**第三部分讲使用**（按任务场景组织的完整操作教程）。
> 
> 文中带 `【实测】` 标记的内容，均在本项目集群上跑过并保留了真实输出；没有标记的属于通用做法或配置示例，未经本环境验证。

## 0. 阅读指引与本环境基线

如果你只有 10 分钟，按这个顺序看：`1.2 控制面与数据面` → `1.4 流量怎么被劫持` → `2.2 版本选择的硬约束` → `3.2 第一个路由`。

本手册所有实测数据来自以下环境，你的环境参数不同，数字会变，但结论和坑是通用的。

| 项目         | 值                                                  |
| ---------- | -------------------------------------------------- |
| 集群         | `pxe-boot-test-1`，单节点                              |
| 节点 IP      | `192.168.200.12`                                   |
| Kubernetes | v1.32.13                                           |
| 操作系统       | Rocky Linux 10.2                                   |
| 容器运行时      | containerd 2.4.2                                   |
| 节点规格       | 8 核 31.5G                                          |
| Istio      | **1.31.5**（client / control plane / data plane 一致） |
| 业务命名空间     | `dev-app`（应用 `maven-demo`）                         |
| 网关 VIP     | `192.168.200.200`（MetalLB 分配）                      |

---

# 第一部分：原理与概念

## 1.1 服务网格解决什么问题

先说清楚"不用网格会怎样"。一个微服务调用链 `A → B → C`，下面这些需求，每一个都要在**每个**服务里重复实现一遍：

- B 有 v1/v2 两个版本，想让 10% 流量走 v2；
- B 偶尔超时，希望 A 调用它时 500ms 就放弃，别拖死线程；
- C 偶发网络抖动，希望失败自动重试 2 次；
- 想知道 A 到 B 的 P99 延迟，以及有多少请求是 5xx；
- 要求内网所有服务间通信加密，且能证明"确实是加密的"；
- 某个服务出问题，希望把它从负载均衡里摘出去几分钟。

传统做法是引入 SDK（Spring Cloud、Dubbo、gRPC 拦截器），把重试、熔断、指标、加密都塞进业务进程。问题很直接：

1. **语言绑死**。Java 的 SDK 管不了那个 Python 写的报表服务、也管不了 Nginx 前面的转发。
2. **升级困难**。改一版熔断策略要所有服务重新发版，几十个服务就是几十次上线。
3. **责任错位**。这些是基础设施关注点，却由业务团队维护，出问题两边扯皮。

服务网格的思路是把这些能力**从进程里挪到进程外**：在每个 Pod 里塞一个代理（sidecar），业务进程的所有进出流量先经过它。重试、熔断、加密、打点全在代理里做，业务代码一行不改，语言无关。

代价也要讲清楚：每个 Pod 多一个容器（内存 ~50-100Mi、CPU 空闲 ~2m）、多一跳网络（本地回环，通常 <1ms）、多一套要维护的控制面。**服务数量少于 10 个、团队没有专职运维时，上网格的收益往往不抵成本。**

## 1.2 控制面与数据面

服务网格在架构上只有两层：

```
┌─────────────────────────────────────────────────────┐
│  控制面 (Control Plane)                              │
│  istiod：把 K8s 里的 Service/CRD 翻译成 Envoy 配置    │
│         签发证书、下发配置、收集状态                    │
└──────────────────┬──────────────────────────────────┘
                   │ xDS 协议（gRPC 长连接，增量推送）
     ┌─────────────┼─────────────┬─────────────┐
     ▼             ▼             ▼             ▼
┌─────────┐   ┌─────────┐   ┌─────────┐   ┌─────────┐
│ Pod A   │   │ Pod B   │   │ Pod C   │   │ 网关     │
│ ┌─────┐ │   │ ┌─────┐ │   │ ┌─────┐ │   │ ┌─────┐ │
│ │Envoy│ │   │ │Envoy│ │   │ │Envoy│ │   │ │Envoy│ │
│ ├─────┤ │   │ ├─────┤ │   │ ├─────┤ │   │ ├─────┤ │
│ │业务 │ │   │ │业务 │ │   │ │业务 │ │   │ │     │ │
│ └─────┘ │   │ └─────┘ │   │ └─────┘ │   │ └─────┘ │
└─────────┘   └─────────┘   └─────────┘   └─────────┘
              数据面 (Data Plane)
```

**数据面**是真正搬流量的那一层，由一堆 Envoy 组成。Envoy 是 C++ 写的高性能 L7 代理，服务网格项目里它是绝对主流选择（也有用 Rust 写的 linkerd2-proxy、用 Go 的 mosn，原理类似）。

**控制面**不碰业务流量，只做配置分发和证书签发。Istio 的控制面是单个二进制 `istiod`。

这个分层带来一个重要特性：**控制面挂了，已有流量不受影响**。因为 Envoy 拿到的是完整配置快照，能自己跑很久。但新 Pod 启不来（拿不到配置和证书），配置也改不了。所以 istiod 不需要多副本扛流量，只需要保证可用性（本环境单副本，够用）。

## 1.3 istiod 内部到底做了什么

早期 Istio 拆成 Pilot / Citadel / Galley / Mixer 四个组件，1.5 之后合并成一个 `istiod`。合并后的职责有四块：

**① 配置翻译（原 Pilot）**
监听 K8s API，把 Service、Endpoints、VirtualService、DestinationRule 等对象翻译成 Envoy 能懂的配置，通过 xDS 推给每个代理。这是 istiod 最主要的工作。

**② 证书签发（原 Citadel）**
内置一个 CA（`istio-ca`），给每个工作负载签发 X.509 证书，证书里绑定的是 **SPIFFE 身份**而不是 IP：

```
spiffe://cluster.local/ns/dev-app/sa/default
        └─信任域─┘ └命名空间┘ └ServiceAccount┘
```

身份绑定 ServiceAccount 这点很关键：它意味着"谁能访问谁"是按 K8s 的 SA 来判定的。

【实测】本环境证书情况：

```bash
$ istioctl proxy-config secret maven-demo-595fdd7b4b-k8z6d.dev-app

RESOURCE NAME     TYPE           STATUS     VALID CERT     SERIAL NUMBER                                NOT AFTER                NOT BEFORE
default           Cert Chain     ACTIVE     true           112356061023399123454180912663191788372    2026-12-11T06:01:14Z     2026-12-10T05:59:14Z
ROOTCA            CA             ACTIVE     true           141248690460324765481768101129417277831    2036-12-07T06:01:14Z     2026-12-10T05:59:14Z
```

工作负载证书有效期 **24 小时**（`05:59:14Z → 06:01:14Z`，注意是 24h 加 2 分钟的重叠窗口），根证书 10 年。istiod 会在到期前自动轮转，**不需要人工干预，也不需要重启 Pod**。这是"证书管理"这件事最省心的地方——相比之下自己维护一套 CA + cert-manager 轮转，工作量差一个数量级。

**③ 配置校验（原 Galley）**
`istioctl analyze` 背后就是它，做静态检查：引用了不存在的 subset、网关端口没开、命名空间没注入却写了 VS，都能提前报出来。

**④ 状态汇总**
`istioctl proxy-status` 看到的就是各代理上报的配置同步状态（SYNCED / STALE / NOT SENT）。

【实测】本环境的同步状态：

```bash
$ istioctl proxy-status
NAME                                     CLUSTER     CDS     LDS     EDS     RDS     ECDS     ISTIOD     VERSION
istio-ingressgateway-c4bd4ffc8-2zpd6...  Kubernetes  SYNCED  SYNCED  SYNCED  NOT SENT -       istiod-... 1.31.5
maven-demo-595fdd7b4b-k8z6d.dev-app      Kubernetes  SYNCED  SYNCED  SYNCED  SYNCED  NOT SENT istiod-... 1.31.5
nettest-...dev-app                       Kubernetes  SYNCED  SYNCED  SYNCED  SYNCED  NOT SENT istiod-... 1.31.5
```

网关那一行的 `RDS: NOT SENT` 是正常的——它当时还没有绑定任何 VirtualService，没有路由可下发。

## 1.4 流量是怎么被"劫持"的

这是理解服务网格最关键的一环，也是最容易被忽略的。Envoy 坐在业务容器旁边，凭什么业务进程发出的请求会自动经过它？

答案是 **iptables 规则重定向**。注入 sidecar 时，Pod 里会多出一个 initContainer `istio-init`，它的唯一作用就是在 Pod 的网络命名空间里写 iptables 规则，然后退出。

【实测】注入后的 Pod 结构（`2/2` = 业务容器 + istio-proxy）：

```bash
$ kubectl -n dev-app get pod maven-demo-595fdd7b4b-k8z6d
NAME                         READY   STATUS    RESTARTS   AGE
maven-demo-595fdd7b4b-k8z6d  2/2     Running   0          25m

$ kubectl -n dev-app get pod maven-demo-595fdd7b4b-k8z6d -o jsonpath='{.spec.initContainers[*].name} {.spec.containers[*].name}'
istio-init ["istio-proxy","maven-demo"]
```

规则的核心逻辑是两条：

```
# 出站：除了 sidecar 自己（UID 1337）和几个保留端口，全部转到 15001
-A ISTIO_OUTPUT -m owner --uid-owner 1337 -j RETURN
-A ISTIO_OUTPUT -p tcp -j REDIRECT --to-port 15001

# 入站：全部转到 15006
-A ISTIO_IN_REDIRECT -p tcp -j REDIRECT --to-port 15006
```

所以任何一个 Pod 里的进程，`connect()` 出去的目标地址都会被内核悄悄改成 `127.0.0.1:15001`，Envoy 在那里监听。

**这里有个必须知道的坑**：`istio-init` 需要 `NET_ADMIN` 和 `NET_RAW` 能力，这在某些安全策略严格的集群（PSP/PSA、OpenShift SCC）里会被拒。解决办法是用 **istio-cni** 插件——把写 iptables 的动作挪到一个 DaemonSet 里用特权跑，业务 Pod 就不用给特权了。生产环境如果卡安全合规，优先上 CNI 模式。

**sidecar 占用的端口**（排障时经常要查，记不住就 `kubectl exec ... -- ss -lntp`）：

| 端口    | 用途                     | 谁来访问                                     |
| ----- | ---------------------- | ---------------------------------------- |
| 15000 | Envoy 管理接口（admin）      | 运维排障，`/config_dump`、`/clusters`、`/stats` |
| 15001 | 出站流量监听                 | 被 iptables 重定向进来的本 Pod 进程                |
| 15006 | 入站流量监听                 | 被 iptables 重定向进来的外部请求                    |
| 15020 | 合并指标 + 健康检查 + pprof    | Prometheus 抓这里                           |
| 15021 | 就绪探针 `/healthz/ready`  | kubelet                                  |
| 15090 | Envoy 原生 Prometheus 指标 | Prometheus（如不用合并）                        |

## 1.5 一次请求的完整路径

假设 `nettest` 要访问 `maven-demo`，两个 Pod 都注入了 sidecar。把路径拆开看：

```
nettest Pod                              maven-demo Pod
┌──────────────────┐                     ┌──────────────────┐
│ wget             │                     │ 业务进程 :8080   │
│   │ connect()    │                     │      ▲           │
│   ▼              │                     │      │ 15006     │
│ iptables 改写成   │                     │      │           │
│ 127.0.0.1:15001  │                     │  ┌───┴────────┐  │
│   │              │                     │  │   Envoy    │  │
│   ▼              │                     │  │  inbound   │  │
│ ┌──────────────┐ │                     │  └───▲────────┘  │
│ │Envoy outbound│ │                     │      │           │
│ │ 按 RDS 选集群 │ │ ── TCP/mTLS ──────► │  15006 重定向    │
│ │ 按 EDS 选端点 │ │   到 Pod IP:8080    │                  │
│ └──────────────┘ │                     │                  │
└──────────────────┘                     └──────────────────┘
```

关键点：

1. **出站方向是"应用 → 本地 Envoy → 对端 Pod IP"**。注意最后落地的是对端 **Pod IP**，不是 ClusterIP——kube-proxy 那层 DNS/Service 解析被 Envoy 接管了（Envoy 自己按 EDS 拿到端点列表并做负载均衡）。
2. **入站方向是"对端 Envoy → 本 Pod 的 15006 → 本地 127.0.0.1:8080"**。业务进程监听的是 127.0.0.1 还是 0.0.0.0 会影响能否被代理转发，Istio 默认兼容两者。
3. **mTLS 发生在两段 Envoy 之间**，也就是"最后一跳"。业务进程看到的是明文 HTTP，加密在 Envoy 到 Envoy 之间完成——这就是为什么业务代码不用改。

【实测】访问日志能完整印证这条路径。业务应用自己的日志里看不出任何网格痕迹，但 sidecar 的日志里有一行：

```
[2026-12-10T06:01:40.631Z] "GET / HTTP/1.1" 200 - via_upstream - "-" 0 79 3 3 "-" "curl/8.12.1"
  "7d980a62-..." "10.244.150.55:8080" "10.244.150.55:8080" inbound|8080|| 127.0.0.6:44149 ...
```

这行的字段含义（排障时天天要看）：

| 字段             | 值                    | 意思                                           |
| -------------- | -------------------- | -------------------------------------------- |
| 响应码            | `200`                | HTTP 状态码                                     |
| response_flags | `-`                  | 无异常。`UF`=上游连接失败、`UO`=上游超时、`NR`=无路由、`FI`=故障注入 |
| 耗时             | `3 3`                | 总耗时 3ms，上游耗时 3ms                             |
| 对端             | `10.244.150.55:8080` | 上下游地址                                        |
| 方向             | `inbound\|8080\|\|`  | 入站、监听 8080、无 subset                          |

出站方向的日志长得不一样，会明确写出选了哪个 subset：

```
outbound|8080|v2|maven-demo-canary.dev-app.svc.cluster.local
```

**这条日志是灰度发布时判断"流量真的到了 v2 吗"的最直接证据**，比数响应体靠谱。

## 1.6 xDS：控制面和数据面之间的语言

Envoy 的配置不是"给一个文件让它读"，而是一套动态发现协议，统称 **xDS**。分五类，各自管一件事：

| 协议      | 全称                 | 管什么                   | Istio 里由谁决定                   |
| ------- | ------------------ | --------------------- | ----------------------------- |
| **LDS** | Listener Discovery | 监听哪些端口、挂什么 filter 链   | 注入模板 + Gateway                |
| **RDS** | Route Discovery    | HTTP 路由规则（匹配条件、超时、重试） | **VirtualService**            |
| **CDS** | Cluster Discovery  | 有哪些上游集群               | **DestinationRule** + Service |
| **EDS** | Endpoint Discovery | 每个集群里有哪些具体 IP         | Endpoints / Pod               |
| **SDS** | Secret Discovery   | 证书和私钥                 | istiod CA                     |

一句话记法：**LDS 决定"门在哪"，RDS 决定"进来的请求往哪走"，CDS 决定"能去哪"，EDS 决定"具体去哪个 IP"，SDS 决定"用什么证书"**。

`istioctl proxy-config` 系列命令就是分别查看这五类配置：

```bash
istioctl proxy-config listener  <pod>   # LDS
istioctl proxy-config route     <pod>   # RDS
istioctl proxy-config cluster   <pod>   # CDS
istioctl proxy-config endpoint  <pod>   # EDS
istioctl proxy-config secret    <pod>   # SDS
```

【实测】`maven-demo` 的 sidecar 订阅了 4 类配置（CDS/LDS/EDS/RDS），网关订阅 3 类（CDS/LDS/EDS，因为当时没绑 VS）。**排障时如果发现某个 Pod 的 RDS 是 `NOT SENT` 而不是 `SYNCED`，通常意味着它没有任何 VirtualService 匹配到它，或者命名空间选择器没对上。**

还有一个概念叫 **ADS（Aggregated Discovery Service）**：把上面五类合并到一个 gRPC 流里按顺序下发，解决"先有 cluster 还是先有 route"的时序依赖问题。Istio 默认开启，不需要你配，但看到 `ads` 字样不用奇怪。

## 1.7 核心 CRD 地图

Istio 的配置对象分两个 API 组：`networking.istio.io`（流量）和 `security.istio.io`（安全）。常用的就下面这些：

| CRD                       | 组          | 一句话职责        | 典型用途                            |
| ------------------------- | ---------- | ------------ | ------------------------------- |
| **VirtualService**        | networking | 定义"请求怎么路由"   | 权重分流、header 路由、重试、超时、故障注入、镜像    |
| **DestinationRule**       | networking | 定义"到某个服务的策略" | 定义 subset、负载均衡算法、连接池、熔断、mTLS 模式 |
| **Gateway**               | networking | 定义"入口监听"     | 把集群外流量接进来（替代 Ingress）           |
| **ServiceEntry**          | networking | 定义"网格外的服务"   | 访问外部 API、注册非 K8s 服务             |
| **Sidecar**               | networking | 限制配置范围       | 大集群里减内存，只下发相关配置                 |
| **EnvoyFilter**           | networking | 直接改 Envoy 配置 | 逃生舱口，慎用                         |
| **PeerAuthentication**    | security   | 服务间 mTLS 模式  | 强制 STRICT                       |
| **RequestAuthentication** | security   | 校验 JWT       | 校验 OIDC token                   |
| **AuthorizationPolicy**   | security   | 谁能访问谁        | 按身份/路径/方法做 ACL                  |
| **Telemetry**             | telemetry  | 指标日志追踪配置     | 关掉某些维度的指标降基数                    |

**VirtualService 和 DestinationRule 的分工是最容易混的**，记住这个比喻：

> VirtualService 是**导航指令**（"去杭州的走这条路"），DestinationRule 是**车辆调度规则**（"去杭州的车分大巴和商务车两个车队，每次派一辆，超载了就熔断"）。
> 
> 没有 DestinationRule 也能路由（直接写 Service 名），但**要用 subset（版本子集）、熔断、连接池，就必须有 DestinationRule**。

## 1.8 路由的匹配顺序

VirtualService 里的 `http` 是一个**有序列表**，从上往下匹配，**第一条命中就停**，不会继续往下看。这个"先到先得"是很多配置写错却不报错的原因。

```yaml
http:
- match:                          # 第 1 条：先拦特例
  - headers:
      x-user-type:
        exact: beta
  route:
  - destination: {host: xxx, subset: v2}
- route:                          # 第 2 条：兜底
  - destination: {host: xxx, subset: v1}
```

如果顺序写反（兜底在前），beta 用户永远进不了 v2，而且**不会报任何错**——`istioctl analyze` 也不报，只有实际测试才发现。

match 里的多个条件之间是 **AND**，同一条件里的多个值是 **OR**。可用的匹配维度：

| 维度     | 写法                                                         | 说明                        |
| ------ | ---------------------------------------------------------- | ------------------------- |
| 路径     | `uri: {exact: /api}` `prefix: /api` `regex: "/v[0-9]+/.*"` | 三种模式互斥                    |
| Header | `headers: {x-user: {exact: "123"}}`                        | 支持 exact / prefix / regex |
| 方法     | `method: {exact: POST}`                                    |                           |
| 查询参数   | `queryParams: {debug: {exact: "true"}}`                    |                           |
| 源标签    | `sourceLabels: {version: v1}`                              | 按**调用方**的 Pod 标签匹配        |
| 源命名空间  | `sourceNamespaces: [dev-app]`                              |                           |
| 端口     | `port: 8080`                                               | 只匹配该端口                    |
| 网关     | `gateways: [mesh]` 或 `[demo-gateway]`                      | `mesh` 表示网格内部流量           |

**`gateways` 字段是最常漏的**：不写默认是 `mesh`（只对内），写了 `demo-gateway` 才对外。想让同一个 VS 既对内又对外，要写 `gateways: ["mesh", "demo-gateway"]`。

## 1.9 mTLS 的原理

双向 TLS（mutual TLS）和普通 HTTPS 的区别：普通 HTTPS 只有服务端出示证书（客户端验证"你是你"），mTLS 是**双方都出示证书**（互相验证）。

在 Istio 里，这条链路是这样的：

```
1. istiod CA 给 Pod A 签发证书（SAN = spiffe://cluster.local/ns/dev-app/sa/default）
2. istiod CA 给 Pod B 签发证书（SAN = spiffe://cluster.local/ns/dev-app/sa/default）
3. A 的 Envoy 发起连接，出示证书
4. B 的 Envoy 验证：签发者是不是我信任的 CA？证书过期没？SAN 是什么身份？
5. B 也出示自己的证书，A 做同样验证
6. 双方协商出会话密钥，后续流量加密
```

私钥**永远不会离开 Pod**——istiod 只签发，不保管。证书通过 SDS 协议推送到 Envoy 的内存里，落在 `/var/run/secrets/istio/` 目录（tmpfs）。

**四种模式**（`PeerAuthentication.spec.mtls.mode`）：

| 模式           | 行为               | 用在哪                      |
| ------------ | ---------------- | ------------------------ |
| `DISABLE`    | 只接受明文            | 迁移期间临时用，或明确不需要加密的内部服务    |
| `PERMISSIVE` | **同时**接受明文和 mTLS | **默认值**。迁移期用，让新旧 Pod 都能通 |
| `STRICT`     | 只接受 mTLS，明文直接拒   | 迁移完成后的目标状态               |
| `UNSET`      | 继承上层配置           | 不显式指定时                   |

为什么默认是 PERMISSIVE？因为网格是渐进接入的：注入了的 Pod 会说 mTLS，没注入的只会说明文。如果默认 STRICT，一注入就全断。**这也是"装了 Istio 但没感觉到加密"的原因——默认状态下加密是"可选"的，不是"强制"的。**

【实测】这个差别非常直观。同一个 `maven-demo`，三种访问方式：

| 访问方式                       | PERMISSIVE 下 | STRICT 下                   |
| -------------------------- | ------------ | -------------------------- |
| 网格内注入 Pod 访问               | 200          | 200                        |
| 节点上直连 Pod IP:8080（明文）      | **200**      | **连接被拒（HTTP 000）**         |
| `test-app` 未注入 Pod 跨命名空间访问 | 200          | `Connection reset by peer` |

第二行是关键：**PERMISSIVE 下"绕过 sidecar 直连 Pod IP"是能通的**。如果你的安全要求是"任何未加密的连接都不能到达业务"，那 PERMISSIVE 等于没设防。这就是必须下发 STRICT 的理由。

## 1.10 与 K8s 原生能力的关系

这块概念容易糊，逐个澄清：

**和 Service / kube-proxy 的关系**
K8s Service 提供的是 L4 的 VIP + DNAT。有了 sidecar 后，Envoy 直接从 EDS 拿到 Pod IP 列表自己负载均衡，**绕过了 kube-proxy 的 iptables 转发**。所以网格内的流量，kube-proxy 基本不参与。但 Service 对象本身仍然是必须的——它是"一组 Pod 的逻辑名"，Envoy 靠它做服务发现。

**和 Ingress 的关系**
Istio 的 `Gateway` + `VirtualService` 可以完全替代 Ingress（本环境实测用 VIP 直连的方式已经跑通）。但两者也可以共存：Ingress 管 L7 常规入口，Istio Gateway 管需要网格能力的入口。**不建议同一域名两边都配**，会出现谁先生效看运气的情况。

**和 NetworkPolicy 的关系**
两者层次不同，是互补而非替代：

|      | NetworkPolicy                | Istio AuthorizationPolicy           |
| ---- | ---------------------------- | ----------------------------------- |
| 工作层  | L3/L4（IP、端口）                 | L4-L7（身份、路径、方法、JWT）                 |
| 依据   | IP 段、命名空间标签                  | SPIFFE 身份（ServiceAccount）           |
| 加密   | 不管                           | 管（配合 mTLS）                          |
| 典型规则 | "只允许 monitoring 命名空间访问 9090" | "只允许 SA=frontend 的 POST /api/order" |

**身份 vs IP 是本质区别**：Pod IP 会变，ServiceAccount 不会。生产上建议两者都配：NetworkPolicy 兜底（防 sidecar 被绕过），AuthorizationPolicy 做精细控制。

**和 ArgoCD / GitOps 的关系**
这是个实际踩过的坑。Istio 的配置对象都是普通 K8s 资源，可以被 ArgoCD 管理。但如果 ArgoCD 管着某个 Deployment，你手动 `kubectl patch` 改了它的 Pod template，`selfHeal` 会给你改回去。

【实测】本环境的 `maven-demo` 由 ArgoCD Application `demo-dev` 管理（autoSync + selfHeal）。给它加灰度标签时：

- ❌ `kubectl rollout restart deploy/maven-demo` —— 会往 Pod template 写 `kubectl.kubernetes.io/restartedAt` 注解，触发 selfHeal 比对，改动被回滚
- ✅ `kubectl -n dev-app delete pod -l app=maven-demo` —— 只删 Pod 不碰 template，ReplicaSet 自动重建，ArgoCD 无感知

## 1.11 为什么要 sidecar 而不是 SDK

这个设计选择的取舍值得单独说，因为它是所有"要不要上网格"讨论的核心。

| 维度    | SDK 模式（Spring Cloud 等） | Sidecar 模式                |
| ----- | ---------------------- | ------------------------- |
| 语言支持  | 绑定特定语言                 | 任何语言，二进制也行                |
| 升级    | 每个服务重新发版               | 重启 Pod 或滚动更新 sidecar      |
| 资源开销  | 进程内，几乎为零               | 每 Pod 50-100Mi + 2m CPU   |
| 延迟    | 无额外跳数                  | 本地回环一跳，<1ms               |
| 故障域   | 和业务同进程，可能互相拖累          | 独立容器，可单独限流                |
| 排障    | 应用日志                   | 需要懂 Envoy 日志和 config_dump |
| 运维复杂度 | 低                      | 高（多一层控制面要维护）              |

还有一个正在兴起的第三种方案：**Sidecar-less**（Istio 的 ambient mode，用 ztunnel 做 L4、waypoint proxy 做 L7）。它把 L4 能力下沉到节点级 DaemonSet，只有需要 L7 治理的服务才起独立代理，能显著降低资源开销。1.31 里 ambient 是 beta 状态，**生产上还不建议全面替换 sidecar**，但值得关注——这是未来两三年的方向。

---

# 第二部分：安装

## 2.1 前置条件

装之前先确认这几件事，否则会卡在半路：

| 检查项                | 命令                                         | 要求                      |
| ------------------ | ------------------------------------------ | ----------------------- |
| K8s 版本             | `kubectl version --short`                  | **与 Istio 版本强相关，见 2.2** |
| 集群有默认 StorageClass | `kubectl get sc`                           | 不是必须，但很多可观测组件要          |
| 有 LoadBalancer 能力  | `kubectl get svc -A \| grep LoadBalancer`  | 网关要外网 IP，裸金属需要 MetalLB  |
| 节点资源               | `kubectl top node`                         | 至少留 1C/2G 给控制面          |
| 能拉镜像               | `crictl pull docker.io/istio/pilot:1.31.5` | 离线环境需提前准备               |
| CNI 是否限制特权         | `kubectl get psp` 或查 PSA 标签                | 限制严格则需用 istio-cni 模式    |

资源估算（本环境实测值，可作下限参考）：

| 组件                   | CPU    | 内存   | 说明                  |
| -------------------- | ------ | ---- | ------------------- |
| istiod               | 2m（空闲） | 72Mi | 配置量大的集群会到 200-500Mi |
| istio-ingressgateway | 2m（空闲） | 49Mi | 按流量增长               |
| 每个 sidecar           | 2m（空闲） | 53Mi | 有流量时随并发上升           |

## 2.2 版本选择的硬约束 ⚠️

**这是整个安装过程最容易踩、后果最严重的坑。**

Istio 每个版本都有一个"最低 K8s 版本"要求。2026-12-02 发布的 Istio 1.32.1 要求 **K8s ≥ 1.33**，而本环境是 1.32.13。

先装 1.32.1，`istioctl x precheck` 直接报错：

```
Error [IST0142] (Cluster) The Kubernetes Version "v1.32.13" is lower than the minimum version: 1.33
```

**但 `istioctl install` 只给 warning，不阻断**。装完之后控制面照样 Running，`proxy-status` 也全 SYNCED，看起来一切正常。这是典型的"假可用"——底层依赖的行为假设已经不成立，只是恰好没触发。

正确做法是**把 precheck 当硬门禁**，脚本里遇到 IST0142 直接退出。降级到 1.31.5 后：

```
$ istioctl x precheck
✔ No issues found when checking the cluster. Istio is safe to install or upgrade!
```

然后用 `istioctl install -y -f` 覆盖安装，输出会明确提示：

```
WARNING: Istio is being downgraded from 1.32.1 to 1.31.5
```

**CRD 不需要删**，覆盖安装会自动处理版本差异。

**版本对应速查**（记忆规则：Istio 通常支持 K8s 的当前版和上两个版本，具体以 `precheck` 为准）：

| Istio  | 最低 K8s   | 备注                    |
| ------ | -------- | --------------------- |
| 1.31.x | 1.30     | K8s 1.32 环境的稳妥选择      |
| 1.32.x | **1.33** | K8s 1.32 环境会报 IST0142 |

不要凭"版本越新越好"选。**先 `precheck`，再决定装哪个。**

## 2.3 三种安装方式的取舍

| 方式                             | 命令                                                | 适合            | 缺点                |
| ------------------------------ | ------------------------------------------------- | ------------- | ----------------- |
| **istioctl**                   | `istioctl install -f xxx.yaml`                    | 快速落地、单集群、实验   | 状态在集群里，GitOps 不友好 |
| **Helm**                       | `helm install istio-base/base + istiod + gateway` | GitOps、需要精细控制 | 三个 chart 有顺序，容易漏  |
| **IstioOperator（Operator 模式）** | 装 operator 后 apply CR                             | 多集群统一管理       | 多一层组件，社区已明确它不再演进  |

**本环境用 istioctl + IstioOperator 配置文件**（不是 Operator 模式，只是复用那个 YAML 格式），原因是单集群、要快速验证、配置文件本身可以进 Git 归档。如果你要上 ArgoCD 管理，建议换成 Helm 三件套。

`istioctl install` 的支持 profile：

| profile   | 装什么                                                 | 用在哪        |
| --------- | --------------------------------------------------- | ---------- |
| `default` | istiod + ingressgateway                             | **生产推荐**   |
| `demo`    | 全套（含 egressgateway、Kiali、Grafana、Jaeger、Prometheus） | 学习演示，资源占用大 |
| `minimal` | 只有 istiod                                           | 只要控制面，网关另装 |
| `remote`  | 只有 istiod，指向外部控制面                                   | 多集群        |
| `empty`   | 什么都不装                                               | 完全自定义      |

本环境用 `default`，因为已有独立的 Prometheus/Grafana/Loki，不需要 demo profile 里那套自带的（会重复部署，白占资源）。

## 2.4 配置文件逐项解读

本环境的完整配置（归档在 `manifests/istio/00-istiooperator.yaml`）：

```yaml
apiVersion: install.istio.io/v1alpha1
kind: IstioOperator
metadata:
  name: istio-control-plane
  namespace: istio-system
spec:
  profile: default
  meshConfig:
    accessLogFile: /dev/stdout        # ① 访问日志
    accessLogEncoding: TEXT
    enablePrometheusMerge: true       # ② 指标合并
  components:
    pilot:
      k8s:
        replicaCount: 1               # ③ 单副本
        resources: {...}
    ingressGateways:
    - name: istio-ingressgateway
      k8s:
        replicaCount: 1
        resources: {...}
  values:
    global:
      proxy:
        resources: {...}              # ④ sidecar 资源
    pilot:
      autoscaleEnabled: false         # ③ 关自动伸缩
    gateways:
      istio-ingressgateway:
        autoscaleEnabled: false
  defaultConfig:
    holdApplicationUntilProxyStarts: true   # ⑤ 启动顺序
```

**① `accessLogFile: /dev/stdout`——不加这个就看不到访问日志**

Istio 默认**关闭**访问日志（性能考虑）。不开的话，`kubectl logs <pod> -c istio-proxy` 里什么都没有，排查故障时完全没有抓手。

写到 `/dev/stdout` 而不是文件，是为了让容器运行时（containerd）接管日志，再被 filelog 采进 Loki。编码选 `TEXT` 而不是 `JSON`，因为 TEXT 更适合人眼扫，JSON 更适合机器解析——规模大了之后建议换 JSON。

**② `enablePrometheusMerge: true`——避免抓两次**

开启后，应用自己暴露的 `/metrics` 和 Envoy 的指标会在 **15020** 端口合并输出一份，Prometheus 只抓一个端口就行。不开的话要用两个 job，容易重复。

**③ 单副本 + 关自动伸缩**

`istiod` 是配置分发组件，不承载业务流量，单副本完全够用（挂了只影响新 Pod 启动和配置变更，已有流量不受影响）。关掉 HPA 是因为单节点集群里 HPA 没有意义，而且会引入不确定的抖动。

生产环境如果控制面要 HA，配 2-3 副本 + `topologySpreadConstraints` 打散。

**④ sidecar 资源限制**

```yaml
global:
  proxy:
    resources:
      requests: {cpu: 50m, memory: 96Mi}
      limits:   {cpu: "1",  memory: 512Mi}
```

`cpu: "1"` 这个 limit 是**必须改的**——Istio 默认 sidecar CPU limit 是 2 核，在配额紧张的命名空间里，一个 sidecar 就能吃掉大半配额。

【实测】本环境就撞过这个坑：`ResourceQuota env-quota` 的 `limits.cpu` 只有 4 核，加第二个版本的 Pod 时直接：

```
Error from server (Forbidden): error when creating: pods "..." is forbidden:
exceeded quota: env-quota, requested: limits.cpu=1, used: limits.cpu=3400m, limited: limits.cpu=4
```

除了改全局配置，还可以**按 Pod 单独压**（更精准，不影响其他服务）：

```yaml
metadata:
  annotations:
    sidecar.istio.io/proxyCPULimit: "300m"
    sidecar.istio.io/proxyMemoryLimit: "256Mi"
```

【实测】压完后命名空间 `limits.cpu` 从 3400m 降到 **3100m**，v2 顺利起来了。

**⑤ `holdApplicationUntilProxyStarts: true`**

没有这个配置，业务容器和 sidecar 是并行启动的。业务容器可能比 sidecar 先就绪，此时它的出站请求会被 iptables 转到 15001——但 Envoy 还没起来，连接直接被拒。表现就是**Pod 刚启动时偶发连接失败，几秒后自愈**。

开启后，kubelet 会等 sidecar 的就绪探针（15021）通过才启动业务容器，从根上消除这个竞态。**这个配置应该默认打开。**

## 2.5 安装步骤

完整流程（脚本 `scripts/istio/800-install-istio.sh` 已封装，这里展开说明每一步）：

**第 1 步：下载 istioctl**

```bash
# 确认目标版本后下载（注意版本号要和 K8s 匹配）
export ISTIO_VERSION=1.31.5
curl -sL https://github.com/istio/istio/releases/download/${ISTIO_VERSION}/istioctl-${ISTIO_VERSION}-linux-amd64.tar.gz \
  -o /tmp/istioctl.tar.gz
tar -xzf /tmp/istioctl.tar.gz -C /tmp/
install -m 755 /tmp/istioctl /usr/local/bin/istioctl
istioctl version --remote=false
```

预期输出：`client version: 1.31.5`

**第 2 步：precheck（门禁，不通过就停）**

```bash
istioctl x precheck
```

必须看到 `✔ No issues found`。如果出现 `IST0142`，**换版本，不要继续**。

**第 3 步：安装**

```bash
istioctl install -y -f /tmp/istio-values.yaml
```

【实测】本环境安装耗时 **5 秒**（镜像已缓存）。首次拉镜像会慢很多，`pilot:1.31.5` 约 80.6MB，`proxyv2:1.31.5` 约 96.6MB。

预期输出末尾：

```
✔ Istio core installed
✔ Istiod installed
✔ Ingress gateways installed
✔ Installation complete
```

**第 4 步：等就绪**

```bash
kubectl -n istio-system rollout status deploy/istiod --timeout=180s
kubectl -n istio-system rollout status deploy/istio-ingressgateway --timeout=180s
kubectl -n istio-system get pods
```

【实测】结果：

```
NAME                                    READY   STATUS    RESTARTS   AGE
istiod-7499bcf5c8-7cwhw                 1/1     Running   0          3m
istio-ingressgateway-c4bd4ffc8-2zpd6    1/1     Running   0          3m
```

## 2.6 安装后验证清单

装完不要急着用，按这六项确认。

**① 版本三处一致**

```bash
istioctl version
```

```bash
client version: 1.31.5
control plane version: 1.31.5
data plane version: 1.31.5 (4 proxies)
```

三者不一致说明有残留 Pod 没重启（升级场景常见）。

**② 网关拿到外部 IP**

```bash
kubectl -n istio-system get svc istio-ingressgateway
```

【实测】

```
NAME                   TYPE           CLUSTER-IP     EXTERNAL-IP       PORT(S)
istio-ingressgateway   LoadBalancer   10.99.236.175  192.168.200.200   15021:30959/TCP,80:31738/TCP,443:32092/TCP
```

`EXTERNAL-IP` 是 `<pending>` 说明没有 LoadBalancer 实现，裸金属集群要装 MetalLB。本环境的 MetalLB 池是 `corp-pool: 192.168.200.200-192.168.200.215`，原 nginx 边缘网关占了 `.210`。

**③ 控制面健康**

```bash
kubectl -n istio-system get pods -l app=istiod
kubectl -n istio-system logs deploy/istiod --tail=30 | grep -i error
```

**④ CRD 齐全**

```bash
kubectl get crd | grep istio.io | wc -l
```

1.31 大约 20+ 个。少了说明安装中断。

**⑤ 集群配置检查**

```bash
istioctl analyze -A
```

新装的集群应该只有预期内的 warning（比如某些命名空间有 Pod 没注入）。

**⑥ 端到端连通性**

起一个临时 Pod 测一下（注意配额，要带 resources）：

```bash
kubectl -n dev-app run curl-test --image=curlimages/curl:8.12.1 --rm -it --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"curl-test","image":"curlimages/curl:8.12.1","resources":{"requests":{"cpu":"50m","memory":"64Mi"},"limits":{"cpu":"200m","memory":"128Mi"}}}]}}' \
  -- curl -s http://maven-demo:8080/
```

【实测】不带 resources 会被配额直接拒（`must specify limits.cpu`），这是 `env-quota` 设了 `limits.cpu` 的必然结果。

## 2.7 镜像与离线环境

**结论先行：本环境放弃转存 Harbor，直接用 `docker.io/istio/*`。**

理由是转存这条路走不通，试了两次都失败：

| 尝试            | 命令                                                                                                              | 结果                                                     |
| ------------- | --------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------ |
| 直接 tag + push | `ctr -n k8s.io images tag docker.io/istio/pilot:1.31.5 192.168.200.12:30090/library/istio/pilot:1.31.5` 然后 push | `content digest sha256:...: not found`                 |
| 加平台参数         | `ctr images push --platform linux/amd64 ...`                                                                    | Harbor 返回 `400 Bad Request / blob unknown to registry` |

根因是**多架构镜像的 manifest list 问题**：本地只缓存了 amd64 那一个架构的层，但 `ctr push` 推的是 manifest list（index），其中引用的其他架构 blob 在本地不存在。加 `--platform` 后仍然推 index 而不是单架构 manifest，Harbor 校验失败。

如果确实需要转存，正确做法是用 `skopeo copy --all` 或 `crane copy` 这类工具，它们会正确处理 manifest list：

```bash
skopeo copy --all --dest-tls-verify=false \
  docker://docker.io/istio/pilot:1.31.5 \
  docker://192.168.200.12:30090/library/istio/pilot:1.31.5
```

**纯离线环境的准备方式**：

```bash
# 在有网的机器上导出
istioctl manifest generate -f istio-values.yaml > manifest.yaml
grep 'image:' manifest.yaml | awk '{print $2}' | sort -u   # 得到镜像清单

# 逐个 save
docker pull docker.io/istio/pilot:1.31.5
docker save docker.io/istio/pilot:1.31.5 -o pilot.tar
# 拷到目标机后
ctr -n k8s.io images import pilot.tar
```

需要的镜像就两个：`istio/pilot:<ver>`（控制面）和 `istio/proxyv2:<ver>`（sidecar + 网关）。

【实测】拉取速度参考：`pilot` 80.6MB / 7.6s，`proxyv2` 96.6MB / 6.5s（内网 Harbor 加速下）。

## 2.8 升级、降级与卸载

**升级前必做**：`istioctl x precheck` + 看官方 upgrade notes。跨 minor 版本不要跳（1.30 → 1.32 要经过 1.31）。

```bash
# 升级（原地覆盖，会滚动重启控制面）
istioctl upgrade -f /tmp/istio-values.yaml

# 或先看它会改什么
istioctl upgrade --dry-run -f /tmp/istio-values.yaml
```

**降级**：直接 `install` 低版本即可，会提示 `WARNING: Istio is being downgraded from X to Y`，CRD 保留。

**卸载**：

```bash
# ⚠️ 只写 -y 会直接报错
$ istioctl uninstall -y
Error: at least one of the --revision (or --set revision), --filename or --purge flags must be set

# 正确写法（保留 CRD，便于重装）
istioctl uninstall -y --purge=false

# 彻底清（连 CRD 一起删，配置全丢）
istioctl uninstall -y --purge
```

卸载后记得清残留：

```bash
kubectl delete ns istio-system
kubectl label ns dev-app istio-injection-
```

---

# 第三部分：使用教程

这一部分按"你要干什么"来组织，不按组件顺序。每个小节都是：**目标 → 完整配置 → 操作命令 → 怎么验证 → 注意什么**。

## 3.1 给命名空间开启注入

**目标**：让 `dev-app` 里新建的 Pod 自动带上 sidecar。

**方式一：自动注入（推荐）**

```bash
kubectl label namespace dev-app istio-injection=enabled --overwrite
```

**方式二：按 revision 注入（多版本共存时必须用这个）**

```bash
# 查有哪些 revision
istioctl tag list

# 给命名空间打 revision 标签
kubectl label namespace dev-app istio.io/rev=1-31-5 --overwrite

# 打了 revision 标签就要去掉 istio-injection，两者不能共存
kubectl label namespace dev-app istio-injection-
```

**方式三：单个 Pod 强制/禁止**

在 Pod template 的 annotation 上覆盖命名空间策略：

```yaml
metadata:
  annotations:
    sidecar.istio.io/inject: "true"    # 命名空间没开，这个 Pod 也要注入
    # sidecar.istio.io/inject: "false" # 命名空间开了，这个 Pod 例外
```

**⚠️ 关键：改完标签，已经在跑的 Pod 不会有 sidecar。**

注入只发生在 **Pod 创建时**（通过 mutating webhook 改 Pod spec），不是"给命名空间打个标签所有 Pod 立刻生效"。

【实测】本环境给 `dev-app` 打标签后，两个已经在运行的 `demo-nginx-*` Pod 没有重建，所以没有 sidecar，`istioctl analyze` 报了：

```
Warning [IST0103] (Pod dev-app/demo-nginx-5554bd6dc6-llfpc)
  The Pod is missing the Istio proxy. This can often be resolved by restarting the pod.
```

这是**预期行为**，不是配置错误。

**怎么重建 Pod**——这里有个坑：

```bash
# ❌ 不要用这个（如果 Pod 由 ArgoCD 管理）
kubectl -n dev-app rollout restart deploy/maven-demo

# ✅ 用这个
kubectl -n dev-app delete pod -l app=maven-demo
```

`rollout restart` 会往 Deployment 的 Pod template 里写 `kubectl.kubernetes.io/restartedAt: "2026-12-10T..."` 注解。如果这个 Deployment 由 ArgoCD 以 `selfHeal: true` 管理，ArgoCD 会发现 Git 里的 template 没有这个注解，判定为漂移，然后**把你的改动连同 sidecar 一起回滚掉**。

删 Pod 不碰 template，ReplicaSet 会自动补一个新的，ArgoCD 完全无感知。

**验证注入成功**：

```bash
kubectl -n dev-app get pods
```

【实测】注入后：

```
NAME                          READY   STATUS    RESTARTS   AGE
maven-demo-8494cd845b-hrslf   2/2     Running   0          18s
```

`READY` 从 `1/1` 变成 `2/2` 就是成功了。再确认容器名：

```bash
kubectl -n dev-app get pod maven-demo-8494cd845b-hrslf \
  -o jsonpath='{.spec.containers[*].name}{"\n"}{.spec.initContainers[*].name}{"\n"}'
```

```
istio-proxy maven-demo
istio-init
```

## 3.2 第一个路由：权重分流

**目标**：把 `maven-demo` 的流量按 80/20 分到 v1 和 v2。

### 3.2.1 准备两个版本

这里有个**必须先解决的前置问题**：`maven-demo` 由 Helm release 管理，Deployment 的 selector 是 `app: maven-demo` 且**不可变**。

如果 v2 也打 `app: maven-demo`：

- v2 的 Pod 一创建，v1 的 ReplicaSet 就认为"这是我应该管的副本"，把它删掉
- 两个 ReplicaSet 抢同一批 Pod，副本数根本对不上

所以标签设计必须是：

|                | v1（原有）       | v2（新增）              |
| -------------- | ------------ | ------------------- |
| `app`          | `maven-demo` | **`maven-demo-v2`** |
| `version`      | `v1`         | `v2`                |
| `canary-group` | `maven-demo` | `maven-demo`        |
| 管理方式           | 原 Deployment | 独立 Deployment       |

`app` 不同 → 互相不干扰；`canary-group` 相同 → 可以挂在同一个 Service 下。

给 v1 补标签（只加 template label，不动 selector）：

```bash
kubectl -n dev-app patch deploy maven-demo --type=merge \
  -p '{"spec":{"template":{"metadata":{"labels":{"version":"v1","canary-group":"maven-demo"}}}}}'
```

创建 v2（完整文件见 `manifests/istio/20-maven-demo-v2.yaml`）：

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: maven-demo-v2
  namespace: dev-app
spec:
  replicas: 1
  strategy:
    type: Recreate          # 配额紧张时用 Recreate，避免 maxSurge 起不来
  selector:
    matchLabels:
      app: maven-demo-v2
  template:
    metadata:
      labels:
        app: maven-demo-v2
        version: v2
        canary-group: maven-demo
      annotations:
        sidecar.istio.io/proxyCPULimit: "300m"     # 单独压 sidecar
        sidecar.istio.io/proxyMemoryLimit: "256Mi"
    spec:
      containers:
      - name: maven-demo
        image: 192.168.200.12:30090/apps/maven-demo:1.0.65-1125220f4d83
        ports:
        - containerPort: 8080
        resources:
          requests: {cpu: 100m, memory: 256Mi}
          limits:   {cpu: 500m, memory: 512Mi}
```

**镜像 tag 一定要去 registry 里核对**，不要猜。

【实测】曾把 tag 猜成 `1.0.65-1d1e2e2c3e6c`（凭印象拼的 commit hash），结果：

```
Failed to pull image "...:1.0.65-1d1e2e2c3e6c": not found
```

查现网后确认是 `1.0.65-1125220f4d83`。本环境三个环境的真实 tag：

| 环境   | tag                   |
| ---- | --------------------- |
| dev  | `1.0.64-1125220f4d83` |
| test | `1.0.65-1125220f4d83` |
| prod | `1.0.66-1125220f4d83` |

### 3.2.2 建灰度 Service

```yaml
apiVersion: v1
kind: Service
metadata:
  name: maven-demo-canary
  namespace: dev-app
spec:
  selector:
    canary-group: maven-demo     # 两个版本都能匹配
  ports:
  - port: 8080
    targetPort: 8080
```

**原来的 `svc/maven-demo` 不要动**——它的 selector 是 `app: maven-demo`，只会选中 v1，线上流量不受影响。这是"灰度不影响生产"的关键设计。

验证端点：

```bash
kubectl -n dev-app get endpoints maven-demo maven-demo-canary
```

【实测】

```
maven-demo         10.244.150.25:8080                    ← 只有 v1
maven-demo-canary  10.244.150.25:8080,10.244.150.59:8080 ← v1 + v2
```

### 3.2.3 定义 subset

```yaml
apiVersion: networking.istio.io/v1
kind: DestinationRule
metadata:
  name: maven-demo-canary
  namespace: dev-app
spec:
  host: maven-demo-canary.dev-app.svc.cluster.local
  subsets:
  - name: v1
    labels:
      version: v1
  - name: v2
    labels:
      version: v2
```

`subsets[].labels` 是对 **Pod 标签**的选择器。上面这两个 subset 之所以能区分开，就是因为 3.2.1 里给 v1/v2 打了不同的 `version` 标签。

### 3.2.4 配置权重

```yaml
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: maven-demo-canary
  namespace: dev-app
spec:
  hosts:
  - maven-demo-canary.dev-app.svc.cluster.local
  http:
  - route:
    - destination:
        host: maven-demo-canary.dev-app.svc.cluster.local
        subset: v1
        port:
          number: 8080
      weight: 80
    - destination:
        host: maven-demo-canary.dev-app.svc.cluster.local
        subset: v2
        port:
          number: 8080
      weight: 20
```

`weight` 之和必须是 100（不校验，写错了行为未定义）。

### 3.2.5 验证分流比例

关键点：**怎么知道每个请求走了哪个版本？** 靠响应体。`maven-demo` 的返回里自带版本字段：

```json
{"app":"maven-demo","version":"1.0.64-1125220f4d83","env":"dev","total":71.09}
```

所以统计脚本是：

```bash
kubectl -n dev-app exec nettest -c nettest -- sh -c \
  'for i in $(seq 1 100); do wget -qO- -T 5 http://maven-demo-canary:8080/; echo; done' \
  2>/dev/null | grep -o '"version":"[^"]*"' | sort | uniq -c
```

【实测】三组权重的真实结果：

| 配置      | 期望        | 实测             |
| ------- | --------- | -------------- |
| 80 / 20 | 80% / 20% | **82% / 18%**  |
| 50 / 50 | 50% / 50% | **47% / 53%**  |
| 0 / 100 | 全 v2      | **20/20 全 v2** |

100 次采样有 ±3% 的波动是正常的（Envoy 用的加权随机，不是严格轮询）。想更精确就加大样本量，或看 Prometheus 里的 `istio_requests_total` 按 `destination_version` 分组。

**权重改完立即生效，不需要重启任何 Pod。** 这是网格相对"发版式灰度"的最大优势——调比例是改一个配置对象，秒级完成。

改权重：

```bash
kubectl -n dev-app patch virtualservice maven-demo-canary --type=json \
  -p '[{"op":"replace","path":"/spec/http/0/route/0/weight","value":50},
       {"op":"replace","path":"/spec/http/0/route/1/weight","value":50}]'
```

脚本方式（`scripts/istio/803-deploy-canary.sh`）：

```bash
bash scripts/istio/803-deploy-canary.sh weight 50 50   # 50/50
bash scripts/istio/803-deploy-canary.sh weight 0 100   # 全量切 v2
bash scripts/istio/803-deploy-canary.sh down           # 回滚
```

### 3.2.6 确认流量真的到了 v2

看 sidecar 日志里的 cluster 名：

```bash
kubectl -n dev-app logs <v2-pod> -c istio-proxy --tail=20 | grep inbound
kubectl -n dev-app logs <v1-pod> -c istio-proxy --tail=20 | grep outbound
```

【实测】出站日志会明确写出选了哪个 subset：

```
outbound|8080|v2|maven-demo-canary.dev-app.svc.cluster.local
```

**这条日志是灰度验证最硬的证据**，比数响应体更直接，因为它证明"Envoy 的路由决策"而不仅仅是"应用返回了什么"。

## 3.3 金丝雀发布的完整节奏

把 3.2 的零件组装成一套可复用的发布流程：

| 阶段  | 权重                             | 观察什么                  | 停留时长   |
| --- | ------------------------------ | --------------------- | ------ |
| 部署  | 新版本 0                          | Pod 是否 Ready、启动日志有无异常 | 5 分钟   |
| 冒烟  | 内部测试流量 100% 打到新版本              | 功能正确性                 | 10 分钟  |
| 小流量 | 5%                             | 错误率、P99 延迟、日志异常       | 30 分钟  |
| 扩大  | 25% → 50%                      | 同上                    | 各 1 小时 |
| 全量  | 100%                           | 同上                    | 观察 1 天 |
| 收尾  | 删旧 Deployment，把新版本改回原 `app` 标签 | —                     | —      |

**每一步的判定依据**（PromQL，配合本环境已接入的指标）：

```promql
# 新版本错误率
sum(rate(istio_requests_total{
  destination_workload="maven-demo-v2",
  response_code=~"5.."}[5m]))
/
sum(rate(istio_requests_total{destination_workload="maven-demo-v2"}[5m]))

# 新旧版本延迟对比
histogram_quantile(0.99,
  sum by (destination_version) (rate(istio_request_duration_milliseconds_bucket{
    destination_workload=~"maven-demo.*"}[5m])))
```

**回滚只要一条命令**：

```bash
kubectl -n dev-app patch virtualservice maven-demo-canary --type=json \
  -p '[{"op":"replace","path":"/spec/http/0/route/0/weight","value":100},
       {"op":"replace","path":"/spec/http/0/route/1/weight","value":0}]'
```

秒级生效，比"重新部署旧版本镜像"快一个数量级。

## 3.4 Header 路由（A/B 测试）

**目标**：内部测试人员带着特定 header 时走新版本，普通用户走老版本。

**和权重的区别**：权重是"随机分配"，Header 路由是"确定性分配"，适合需要固定人群验证的场景（比如让 QA 团队先试）。

```yaml
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: maven-demo-canary
  namespace: dev-app
spec:
  hosts:
  - maven-demo-canary.dev-app.svc.cluster.local
  http:
  - match:                        # ① 特例在前
    - headers:
        x-user-type:
          exact: beta
    route:
    - destination:
        host: maven-demo-canary.dev-app.svc.cluster.local
        subset: v2
        port: {number: 8080}
  - route:                        # ② 兜底在后
    - destination:
        host: maven-demo-canary.dev-app.svc.cluster.local
        subset: v1
        port: {number: 8080}
```

**顺序绝不能反。** 兜底规则放在前面，后面所有 match 都永远不会命中，而且不报错。

验证：

```bash
# 普通用户
kubectl -n dev-app exec nettest -c nettest -- wget -qO- -T 5 http://maven-demo-canary:8080/

# beta 用户
kubectl -n dev-app exec nettest -c nettest -- \
  wget -qO- -T 5 --header='x-user-type: beta' http://maven-demo-canary:8080/
```

【实测】

```
普通用户（无 header）:           {"version":"1.0.64-1125220f4d83"}   ← v1
beta 用户（x-user-type: beta）: {"version":"1.0.65-1125220f4d83"}   ← v2
连续 20 次 beta:                20 × "1.0.65-1125220f4d83"          ← 100% 稳定
```

**20 次全部命中 v2，说明 Header 路由是确定性的**，不像权重有波动。

实际生产中 header 不会手工传，通常由 API 网关或前端注入（比如登录后根据用户标签写入 `x-user-type`）。**注意 header 可以被客户端伪造**——如果要防伪造，需要配合 `RequestAuthentication` 校验 JWT，从 token 里取 claim 而不是信 header。

## 3.5 流量镜像（影子流量）

**目标**：把生产流量复制一份打到新版本，新版本的响应直接丢弃，只用来看"新版本会不会崩、日志有没有异常"。

这是**上线前风险最低的验证方式**——真实流量、真实数据，但用户完全感知不到。

```yaml
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: maven-demo-canary
  namespace: dev-app
spec:
  hosts:
  - maven-demo-canary.dev-app.svc.cluster.local
  http:
  - route:
    - destination:
        host: maven-demo-canary.dev-app.svc.cluster.local
        subset: v1
        port: {number: 8080}
    mirror:                              # 影子目标
      host: maven-demo-canary.dev-app.svc.cluster.local
      subset: v2
      port: {number: 8080}
    mirrorPercentage:
      value: 100                         # 100% 复制
```

验证：

```bash
# 客户端看到的应该全是 v1
kubectl -n dev-app exec nettest -c nettest -- sh -c \
  'for i in $(seq 1 20); do wget -qO- -T 5 http://maven-demo-canary:8080/; echo; done' \
  2>/dev/null | grep -o '"version":"[^"]*"' | sort | uniq -c

# v2 的日志里应该出现同样数量的请求
kubectl -n dev-app logs <v2-pod> -c istio-proxy --tail=50 | grep inbound | wc -l
```

【实测】

```
客户端：20 × "1.0.64-1125220f4d83"    ← 全部拿到 v1 的响应
v2 影子收到请求数 = 20               ← v2 也处理了 20 次，但响应被丢弃
```

v2 的日志长这样：

```
"GET / HTTP/1.1" 200 - via_upstream - "-" 0 79 42 0 "10.244.150.58" "Wget" ...
```

**注意镜像流量的三个限制**：

1. **只有请求被复制，响应不回传**。所以新版本如果"写数据库"会真的写进去——对有过副作用的接口要慎用，或者让新版本连只读库。
2. **镜像流量不计入主请求的超时和重试**，主请求不等影子响应。
3. **`mirrorPercentage` 是 1.24 之后的写法**，更早的版本用 `mirrorPercentage: {value: 50}` 里的 `value` 是浮点数 0-100。

## 3.6 超时、重试与熔断

这是三个不同的机制，经常被混为一谈。

| 机制     | 解决什么             | 配置位置                               | 生效粒度   |
| ------ | ---------------- | ---------------------------------- | ------ |
| **超时** | 上游太慢，别一直等        | VirtualService `http[].timeout`    | 单次请求   |
| **重试** | 上游偶发失败，再试一次可能就好了 | VirtualService `http[].retries`    | 单次请求   |
| **熔断** | 上游持续坏，别再往里送流量    | DestinationRule `outlierDetection` | 整个上游实例 |

### 3.6.1 超时

```yaml
http:
- timeout: 3s
  route:
  - destination: {host: xxx, subset: v1, port: {number: 8080}}
```

**⚠️ 超时的效果和你想的可能不一样。** 

【实测】配 `fault.delay: 3s` + `timeout: 1s`，期望 1 秒就返回 504，实际**等满 3 秒返回 200**。

原因是**故障注入的位置在路由之前**：

```
请求 → [fault filter] → [router filter] → 上游
              ↑              ↑
        delay 在这里加    timeout 从这里开始计时
```

`fault.delay` 在 router filter **之前**执行，而 `timeout` 是从 router 开始计时的，所以 delay 的 3 秒根本没被计入。要验证 timeout，必须有**真实变慢的上游**（比如让应用 sleep 5 秒），不能用 fault.delay 模拟。

这个坑的价值在于：**不要用 fault.delay 做超时测试**，会得出"超时没生效"的错误结论。

### 3.6.2 重试

```yaml
http:
- retries:
    attempts: 4              # 总共 4 次（1 次原始 + 3 次重试）
    perTryTimeout: 1s        # 每次尝试的超时
    retryOn: 5xx,reset,connect-failure,retriable-4xx
  route:
  - destination: {host: xxx, subset: v1, port: {number: 8080}}
```

`retryOn` 可用的值：

| 值                 | 含义          |
| ----------------- | ----------- |
| `5xx`             | 上游返回 5xx    |
| `gateway-error`   | 502/503/504 |
| `reset`           | 连接被重置       |
| `connect-failure` | 连接失败        |
| `retriable-4xx`   | 429 等       |
| `refused-stream`  | 上游拒绝流       |

**⚠️ 这里有个非常反直觉的行为：重试不会换 subset。**

【实测】设计了一个对照实验：`maven-demo-canary` 分 50% 流量到 v3（v3 全部返回 500），50% 到正常版本。

| 配置                             | 成功率 |
| ------------------------------ | --- |
| 无重试                            | 57% |
| `attempts: 4` + `retryOn: 5xx` | 54% |

看起来重试完全没生效。但换个角度看"v3 收到了多少请求"：

| 配置            | v3 收到的请求数         |
| ------------- | ----------------- |
| 无重试           | 1                 |
| `attempts: 4` | **5**（1 主 + 4 重试） |

**重试确实发生了 5 次，但每次都回到同一个 subset**。Envoy 的重试是"在同一 cluster 内换端点"，而 subset 是一个独立的 cluster——重试不会跨 cluster 重新做加权选择。

所以：**如果坏的是整个 subset，重试只是在浪费资源，成功率反而可能下降**（54% < 57%，多打了几次坏后端）。

**那重试到底有没有用？** 用"抖动后端"再测——让单个 nginx 随机对 20% 的请求返回 500：

```nginx
split_clients "$request_id" $fault {
    20%  bad;
    *    good;
}
```

| 配置            | 成功率                |
| ------------- | ------------------ |
| 无重试           | 162/200 = **81%**  |
| `attempts: 4` | 200/200 = **100%** |

**结论：重试治"瞬态抖动"，治不了"整桶坏"。** 后者该用熔断（`outlierDetection`）。

这个区别在排障时很关键：看到"加了重试成功率没提升"，先判断是"随机抖动"还是"某个版本整体挂了"，别一头扎进重试配置里改参数。

### 3.6.3 熔断与异常点检测

`DestinationRule` 里有两种"熔断"，含义不同：

**① 连接池限制（connectionPool）——限流式熔断**

```yaml
spec:
  host: maven-demo.dev-app.svc.cluster.local
  trafficPolicy:
    connectionPool:
      tcp:
        maxConnections: 100        # 最大连接数，超了排队
      http:
        http1MaxPendingRequests: 10   # 最大排队请求
        http2MaxRequests: 100          # 最大并发请求
        maxRequestsPerConnection: 10   # 每连接最多几个请求（防长连接不均）
```

这是"过载保护"：并发超过阈值时快速失败，而不是让请求堆积把上游压死。

**② 异常点检测（outlierDetection）——摘除坏实例 **

```yaml
spec:
  host: maven-demo.dev-app.svc.cluster.local
  trafficPolicy:
    outlierDetection:
      consecutive5xxErrors: 5      # 连续 5 次 5xx 就摘除
      interval: 30s                # 每 30 秒统计一次
      baseEjectionTime: 30s        # 至少摘除 30 秒
      maxEjectionPercent: 50       # 最多摘 50%，防止全摘光
```

这是"自动摘除"：某个 Pod 持续返回错误，就把它从负载均衡池里踢出去，过一会儿再试探性放回来。

**关键参数是 `maxEjectionPercent`**。设成 100 的话，如果所有实例都异常，会被全部摘除，导致 503——比"部分失败"更糟。生产上一般设 50%，保证至少一半实例可用。

【实测】3.6.2 里那个"50% 流量打到坏 v3"的场景，如果用 `outlierDetection` 而不是重试：

```yaml
outlierDetection:
  consecutive5xxErrors: 3
  interval: 10s
  baseEjectionTime: 60s
  maxEjectionPercent: 50
```

v3 连续错 3 次后会被摘除 60 秒，这段时间所有流量都走好版本，成功率接近 100%。**这才是"整桶坏"的正确解法。**

## 3.7 故障注入

**目标**：主动制造故障，验证调用方的容错能力（重试、降级、告警是否生效）。

### 3.7.1 注入 HTTP 错误

```yaml
http:
- fault:
    abort:
      percentage:
        value: 100        # 100% 的请求
      httpStatus: 500     # 返回 500
  route:
  - destination: {host: xxx, subset: v2, port: {number: 8080}}
```

【实测】10 次请求全部失败，`curl` 拿到 500，sidecar 日志：

```
"GET / HTTP/1.1" 500 FI fault_filter_abort - "-" 0 18 0 - ... outbound|8080|v2|maven-demo-canary...
```

`FI` = **F**ault **I**njected，这是识别"这是我注入的，不是真故障"的标志。排障时在日志里搜 `FI` 能快速排除人为干扰。

### 3.7.2 注入延迟

```yaml
fault:
  delay:
    percentage:
      value: 100
    fixedDelay: 3s
```

【实测】客户端等满 3 秒后拿到 200。**注意 3.6.1 讲的：delay 不会被 route timeout 截断。**

### 3.7.3 按比例注入

```yaml
fault:
  abort:
    percentage:
      value: 10        # 只有 10% 的请求被注入故障
    httpStatus: 503
```

适合做"混沌测试"——在正常流量里掺 10% 的故障，观察系统的整体错误率是否在告警阈值内。

### 3.7.4 只对特定用户注入

```yaml
http:
- match:
  - headers:
      x-chaos:
        exact: "true"       # 只有带这个 header 的请求才被注入
  fault:
    abort: {percentage: {value: 100}, httpStatus: 500}
  route:
  - destination: {host: xxx, subset: v1}
```

这样可以在生产环境做故障演练，只影响你自己发出的测试请求。

**清理故障注入**：

```bash
kubectl -n dev-app patch virtualservice maven-demo-canary --type=json \
  -p '[{"op":"remove","path":"/spec/http/0/fault"}]'
```

或直接用脚本 `bash scripts/istio/803-deploy-canary.sh fault down`。

---

## 3.8 强制 mTLS

### 3.8.1 从 PERMISSIVE 到 STRICT 的迁移路径

**不要一上来就上 STRICT**，会直接断流。正确顺序是：

| 步骤  | 动作                                | 验证                                                              |
| --- | --------------------------------- | --------------------------------------------------------------- |
| 1   | 确认所有调用方都已注入 sidecar               | `kubectl get pods -A -o json \| jq` 查每个 Pod 的容器数                |
| 2   | 保持 PERMISSIVE，观察 mTLS 流量占比        | `istio_requests_total{connection_security_policy="mutual_tls"}` |
| 3   | 占比接近 100% 后，下发 STRICT（先用 dry-run） | `kubectl apply --dry-run=server`                                |
| 4   | 正式下发 STRICT                       | 三方对照测试                                                          |
| 5   | 灰度观察 24 小时                        | 错误率、5xx                                                         |

**找漏网的未注入 Pod**：

```bash
# 列出所有命名空间的 Pod，标出没有 sidecar 的
kubectl get pods -A -o json | jq -r '
  .items[] |
  select(.metadata.namespace | test("kube-system|istio-system|monitoring") | not) |
  "\(.metadata.namespace)/\(.metadata.name) containers=\(.spec.containers | length)"'
```

`containers=1` 的就是没注入的。

### 3.8.2 下发 STRICT

**命名空间级（最常用）**：

```yaml
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: default            # 名字必须是 default 才是命名空间级默认
  namespace: dev-app
spec:
  mtls:
    mode: STRICT
```

**工作负载级（细粒度）**：

```yaml
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: maven-demo-strict
  namespace: dev-app
spec:
  selector:
    matchLabels:
      app: maven-demo      # 只对这一个工作负载生效
  mtls:
    mode: STRICT
```

**端口级（某端口例外）**：

```yaml
spec:
  selector:
    matchLabels: {app: maven-demo}
  mtls:
    mode: STRICT
  portLevelMtls:
    8080:
      mode: PERMISSIVE     # 这个端口仍接受明文（给老客户端留门）
```

**验证生效**：

```bash
istioctl x describe pod <pod> -n dev-app
```

【实测】

```
Effective PeerAuthentication:
  Workload mTLS mode: STRICT
```

### 3.8.3 三方对照测试（必做）

这是证明"加密真的强制生效"的标准方法，三路都要测：

```bash
# A. 网格内注入 Pod 访问（应该通）
kubectl -n dev-app exec nettest -c nettest -- wget -qO- -T 5 http://maven-demo:8080/

# B. 节点上直连 Pod IP:8080 明文（应该被拒）
POD_IP=$(kubectl -n dev-app get pod -l app=maven-demo -o jsonpath='{.items[0].status.podIP}')
curl -s -o /dev/null -w "%{http_code}\n" --max-time 5 http://${POD_IP}:8080/

# C. 未注入 Pod 从别的命名空间访问（应该被拒）
kubectl -n test-app exec <未注入pod> -- wget -qO- -T 5 http://maven-demo.dev-app.svc.cluster.local:8080/
```

【实测】结果：

| 路径          | PERMISSIVE                                    | STRICT              |
| ----------- | --------------------------------------------- | ------------------- |
| A. 网格内      | `{"app":"maven-demo","version":"1.0.64-..."}` | 同样正常                |
| B. 节点直连明文   | `200`                                         | **`000`（连接被拒）**     |
| C. 未注入跨命名空间 | `200`                                         | **`reset by peer`** |

**B 这一行是最有说服力的证据**：PERMISSIVE 下节点上 `curl` 能直接拿到 200，说明"加密只是可选"；STRICT 下连 TCP 都握不上手。

### 3.8.4 出站方向的 mTLS

`PeerAuthentication` 只管**入站**（"我接受什么"）。出站用什么由 `DestinationRule` 决定：

```yaml
apiVersion: networking.istio.io/v1
kind: DestinationRule
metadata:
  name: maven-demo-mtls
  namespace: dev-app
spec:
  host: maven-demo.dev-app.svc.cluster.local
  trafficPolicy:
    tls:
      mode: ISTIO_MUTUAL
```

模式和用途：

| 模式             | 说明                  | 用在哪               |
| -------------- | ------------------- | ----------------- |
| `DISABLE`      | 明文                  | 明确不需要加密的内部服务      |
| `ISTIO_MUTUAL` | 用 Istio 签发的证书做 mTLS | **网格内默认**，一般不用显式配 |
| `MUTUAL`       | 用自定义证书做 mTLS        | 对接外部 CA           |
| `SIMPLE`       | 只做单向 TLS（像普通 HTTPS） | 访问外部 HTTPS 服务     |

**网格内部的 mTLS 是自动的**：只要两边都注入了、`PeerAuthentication` 是 STRICT，Envoy 会自动用 `ISTIO_MUTUAL`，不需要你写 DestinationRule。

### 3.8.5 验证加密状态

```bash
# 看某个 Pod 的连接是否加密
istioctl x describe pod <pod> -n dev-app | grep -A5 "Transport"

# 看指标
kubectl -n dev-app exec <pod> -c istio-proxy -- \
  curl -s localhost:15020/stats/prometheus | grep 'connection_security_policy="mutual_tls"'
```

【实测】本环境的 mTLS 占比统计有个坑（详见 3.12.3）：**必须只用 `reporter="destination"`**，混入 `reporter="source"` 会得出 50.9% 的错误结论。

## 3.9 授权策略（AuthorizationPolicy）

**目标**：控制"谁能访问谁"，比 NetworkPolicy 更细（能到 HTTP 路径和方法）。

### 3.9.1 三种 action

| action  | 语义               | 注意                       |
| ------- | ---------------- | ------------------------ |
| `ALLOW` | 白名单，只有匹配的放行，其余拒绝 | 有 ALLOW 策略时，**没匹配的默认拒绝** |
| `DENY`  | 黑名单，匹配的拒绝，其余放行   | 优先级最高，先判 DENY            |
| `AUDIT` | 只记日志不拦           | 灰度验证规则用                  |

**判定顺序**：`DENY` → `ALLOW` → 默认。如果同一个工作负载上既有 DENY 又有 ALLOW，DENY 优先。

### 3.9.2 按路径拒绝

```yaml
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: deny-admin-path
  namespace: dev-app
spec:
  action: DENY
  rules:
  - to:
    - operation:
        paths: ["/admin", "/admin/*"]
```

【实测】生效后的结果：

| 请求                 | 状态码               |
| ------------------ | ----------------- |
| `GET /`            | **200 OK**        |
| `GET /admin`       | **403 Forbidden** |
| `GET /admin/users` | **403 Forbidden** |

`/admin/*` 这个通配符覆盖了所有子路径，符合预期。

**⚠️ 这里有个官方 warning 必须理解**：

```
Warning: configured AuthorizationPolicy will deny all traffic to TCP ports under its scope
due to the use of only HTTP attributes in a DENY rule; it is recommended to explicitly
specify the port
```

意思是：这条规则只写了 HTTP 属性（`paths`），但同一个工作负载上如果有 **TCP 端口**（比如 MySQL 3306），那条规则匹配不到任何 HTTP 属性，会被判定为"匹配所有"，**把 TCP 流量也一起拒了**。

解决方法是显式指定端口：

```yaml
spec:
  action: DENY
  rules:
  - to:
    - operation:
        ports: ["8080"]        # 明确只针对 HTTP 端口
        paths: ["/admin", "/admin/*"]
```

**这个坑在多协议工作负载上会直接导致数据库连不上**，排查起来极其费时（应用报"连接超时"，但谁也不会想到是 HTTP 授权策略干的）。

### 3.9.3 按身份允许

**这才是服务网格授权的核心价值**——按 ServiceAccount 身份，而不是 IP：

```yaml
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: allow-frontend-only
  namespace: dev-app
spec:
  selector:
    matchLabels:
      app: maven-demo
  action: ALLOW
  rules:
  - from:
    - source:
        principals:
        - "cluster.local/ns/dev-app/sa/frontend"
    to:
    - operation:
        methods: ["GET", "POST"]
        paths: ["/api/*"]
```

`principals` 的格式是 `cluster.local/ns/<命名空间>/sa/<ServiceAccount>`，注意**没有 `spiffe://` 前缀**（这一层会自动加）。

**为什么比 IP 好**：Pod 重建 IP 就变，但 SA 名不变。写了 IP 白名单的策略，Pod 一重启就失效。

### 3.9.4 按 JWT 允许

```yaml
# 先声明怎么校验 token
apiVersion: security.istio.io/v1
kind: RequestAuthentication
metadata:
  name: jwt-auth
  namespace: dev-app
spec:
  selector:
    matchLabels: {app: maven-demo}
  jwtRules:
  - issuer: "https://keycloak.corp.local/realms/corp"
    jwksUri: "https://keycloak.corp.local/realms/corp/protocol/openid-connect/certs"
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: require-jwt
  namespace: dev-app
spec:
  selector:
    matchLabels: {app: maven-demo}
  action: ALLOW
  rules:
  - from:
    - source:
        requestPrincipals: ["*"]       # 要求有合法 token
    when:
    - key: request.auth.claims[realm_access][roles]
      values: ["admin"]                # 还要求有 admin 角色
```

注意 `RequestAuthentication` 只做**校验**（token 不合法就拒），不合法但不是必须——要有 `AuthorizationPolicy` 才真正"要求必须有 token"。

本环境没配 Keycloak 的 JWT（`keycloak.corp.local` 存在但未接），**这段是配置示例，未经实测**。

## 3.10 网关：把流量接进来

**目标**：让集群外的请求通过 `192.168.200.200:80` 访问 `maven-demo`。

### 3.10.1 两个对象配合

```yaml
# ① Gateway：定义"在哪监听、接受什么协议"
apiVersion: networking.istio.io/v1
kind: Gateway
metadata:
  name: demo-gateway
  namespace: dev-app
spec:
  selector:
    istio: ingressgateway     # 选中 istio-system 里的网关 Pod
  servers:
  - port:
      number: 80
      name: http
      protocol: HTTP
    hosts: ["*"]              # 接受任何 Host
---
# ② VirtualService：定义"接到之后往哪转"
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: maven-demo-gw
  namespace: dev-app
spec:
  hosts: ["*"]
  gateways: ["demo-gateway"]  # ← 关键，不写就只对网格内部生效
  http:
  - route:
    - destination:
        host: maven-demo.dev-app.svc.cluster.local
        port:
          number: 8080
```

**Gateway 和 VirtualService 必须成对出现**。只有 Gateway 没有 VS，请求能进来但没地方去，返回 404；只有 VS 没有 Gateway（或 `gateways` 里没写），外部流量根本到不了。

### 3.10.2 验证

```bash
curl -s -H "Host: demo.local" http://192.168.200.200/
```

【实测】

```
{"app":"maven-demo","version":"1.0.64-1125220f4d83","env":"dev","total":71.09}
```

三次连续请求都返回 200，说明网关转发正常。

**网关侧的日志**能印证这条链路：

```
[2026-12-10T06:36:06.448Z] "GET / HTTP/1.1" 200 - via_upstream - "-" 0 79 5 5
  "192.168.200.12" "curl/8.12.1" "983759ec-..." "demo.local" "10.244.150.25:8080" outbound
```

注意最后是 `outbound`——**网关 Pod 自己也有 sidecar**，它出站到 `dev-app` 时也是 mTLS 加密的。这就是为什么网关到后端不需要额外配置：两边都在网格里，`STRICT` 自动生效。

### 3.10.3 多域名分流

一个网关接多个域名，按 Host 分流：

```yaml
spec:
  hosts: ["app.corp.local"]
  gateways: ["demo-gateway"]
  http:
  - route:
    - destination: {host: frontend.dev-app.svc.cluster.local, port: {number: 80}}
---
spec:
  hosts: ["api.corp.local"]
  gateways: ["demo-gateway"]
  http:
  - route:
    - destination: {host: maven-demo.dev-app.svc.cluster.local, port: {number: 8080}}
```

Gateway 那边的 `hosts` 要包含这些域名（或用 `*`）。

### 3.10.4 配 HTTPS

需要先准备证书 Secret：

```bash
kubectl -n istio-system create secret tls corp-tls \
  --cert=fullchain.pem --key=privkey.pem
```

```yaml
spec:
  selector:
    istio: ingressgateway
  servers:
  - port:
      number: 443
      name: https
      protocol: HTTPS
    tls:
      mode: SIMPLE
      credentialName: corp-tls    # Secret 必须在 istio-system
    hosts: ["app.corp.local"]
```

**注意 `credentialName` 指向的 Secret 必须在 `istio-system` 命名空间**，网关才能读到。这是很常见的配置失败原因。

本环境没有可用证书，**HTTPS 部分未实测**。

### 3.10.5 HTTP 跳 HTTPS

```yaml
servers:
- port: {number: 80, name: http, protocol: HTTP}
  hosts: ["app.corp.local"]
  tls:
    httpsRedirect: true         # 自动 301 到 443
```

## 3.11 出口流量管理

**目标**：网格内的服务要访问集群外的 API（比如第三方支付接口），怎么管。

默认情况下（`outboundTrafficPolicy.mode: ALLOW_ANY`），Pod 可以随便访问外部，Envoy 只是透明转发，**你既看不到指标也管不了**。

改成 `REGISTRY_ONLY` 后，只有显式注册过的外部服务才能访问：

```yaml
spec:
  meshConfig:
    outboundTrafficPolicy:
      mode: REGISTRY_ONLY
```

然后显式注册：

```yaml
apiVersion: networking.istio.io/v1
kind: ServiceEntry
metadata:
  name: external-api
  namespace: dev-app
spec:
  hosts:
  - api.payment.com
  ports:
  - number: 443
    name: https
    protocol: TLS
  resolution: DNS
  location: MESH_EXTERNAL
```

好处：外部依赖变成"白名单"，既能审计又能打指标（`istio_requests_total{destination_service="api.payment.com"}`）。

**注意 `REGISTRY_ONLY` 是全局开关**，改它要重新 apply IstioOperator 并重启 istiod，影响面很大。本环境保持 `ALLOW_ANY`（默认），**这段是配置示例，未实测**。

临时给单个 Pod 放行（不改全局）：

```yaml
metadata:
  annotations:
    traffic.sidecar.istio.io/excludeOutboundIPRanges: "10.0.0.0/8"
```

## 3.12 可观测性

### 3.12.1 指标从哪来

注入 sidecar 后，Pod 会自动带上三个 annotation：

```yaml
prometheus.io/scrape: "true"
prometheus.io/port: "15020"
prometheus.io/path: "/stats/prometheus"
```

【实测】三个端口各自的指标数量：

| 端口           | 路径                  | `istio_*` | `envoy_*`       |
| ------------ | ------------------- | --------- | --------------- |
| 15020        | `/stats/prometheus` | **131**   | 416             |
| 15090        | `/stats/prometheus` | 0         | **416**         |
| istiod:15014 | `/metrics`          | —         | `pilot_*` 205 条 |

15020 是"合并端口"（`enablePrometheusMerge: true` 的效果），把应用自身的指标和 Envoy 指标合在一起输出，所以 `istio_*` 只在这里有。

**最常用的几条指标**：

| 指标                                             | 含义                                                                    |
| ---------------------------------------------- | --------------------------------------------------------------------- |
| `istio_requests_total`                         | 请求总数，按 source/destination/response_code/connection_security_policy 分维 |
| `istio_request_duration_milliseconds`          | 请求耗时直方图                                                               |
| `istio_request_bytes` / `istio_response_bytes` | 请求/响应体大小                                                              |
| `istio_tcp_connections_opened_total`           | TCP 连接数（**只统计 TCP 协议，HTTP 服务无数据**）                                    |
| `istio_agent_cert_expiry_seconds`              | 证书剩余有效期（秒）                                                            |
| `pilot_xds`                                    | istiod 到各代理的 xDS 连接数                                                  |
| `pilot_xds_pushes`                             | 配置推送次数                                                                |

### 3.12.2 接入 Prometheus 的三个坑

**坑 1：ServiceAccount 没权限做 Pod 发现**

原有 12 个 job 全是 `static_configs`（静态目标），SA `prometheus` 从来没做过服务发现。直接加 `kubernetes_sd_configs` 会发现：

```bash
kubectl auth can-i list pods --as=system:serviceaccount:monitoring:prometheus -n dev-app
# no
```

必须补 RBAC：

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: prometheus-pod-discovery
rules:
- apiGroups: [""]
  resources: ["pods", "services", "endpoints", "nodes"]
  verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: prometheus-pod-discovery
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: prometheus-pod-discovery
subjects:
- kind: ServiceAccount
  name: prometheus
  namespace: monitoring
```

**坑 2：只按 scrape=true 过滤会抓到不该抓的**

`otel-collector`（7472 端口）和 `istiod`（15014）也有这个 annotation，但它们没有 `/stats/prometheus` 路径，Prometheus 抓到全是 404：

```
server returned HTTP status 404 Not Found
```

解法是加一个**存在性过滤**——只有真正注入过 sidecar 的 Pod 才有这个 annotation：

```yaml
relabel_configs:
- source_labels: [__meta_kubernetes_pod_annotation_sidecar_istio_io_status]
  action: keep
```

【实测】加了这个过滤后，target 从 7 个降到 3 个，全部 up。

**坑 3：`prometheus.yml` 的缩进是 2 空格**

这是纯格式问题但很容易翻车。`prometheus.yml` 里 `scrape_configs` 下面是 **2 空格**缩进，不是常见的 4 空格。追加 job 时缩进错了会报：

```
yaml.parser.ParserError: while parsing a block mapping ...
expected <block end>, but found '-'
```

另外**改完 ConfigMap 不能立刻 reload**：

```bash
# 错：立即 reload 会用旧配置
kubectl apply -f cm.yaml && curl -X POST localhost:9090/-/reload

# 对：等 kubelet 同步卷（约 60 秒）
kubectl apply -f cm.yaml
sleep 60
kubectl -n monitoring exec deploy/prometheus -- \
  wget -qO- --post-data='' http://localhost:9090/-/reload
```

【实测】没等的话 target 数一直是旧值（26 个），等 60 秒后变成 28 个。

还有一个细节：用 `kubectl create cm --dry-run=client | kubectl apply` 重建 ConfigMap 时，如果中间用 python 处理把 `metadata` 整个 pop 掉了，会报 `resource name may not be empty`。要么保留 metadata，要么用 `kubectl replace`。

### 3.12.3 看板指标的三个语义坑

**坑 1：`istio_agent_cert_expiry_seconds` 本身就是"剩余秒数"**

名字里没写 remaining，很容易以为它是"到期时间戳"，于是写成：

```promql
min(istio_agent_cert_expiry_seconds) - time()      # ❌ 错
```

【实测】会得到 `-1796799072`（约 **-57 年**）。因为实际值就是剩余 84942/85521/85502 秒（≈23.6 小时），再减去当前时间戳（17 亿多秒）当然是巨大的负数。

正确写法：

```promql
min(istio_agent_cert_expiry_seconds) / 3600        # 剩余小时数
```

**坑 2：mTLS 占比必须只用 `reporter="destination"`**

```promql
# ❌ 错：只有 50.9%
sum(rate(istio_requests_total{connection_security_policy="mutual_tls"}[5m]))
/ sum(rate(istio_requests_total[5m]))

# ✅ 对：100%
sum(rate(istio_requests_total{connection_security_policy="mutual_tls",reporter="destination"}[5m]))
/ sum(rate(istio_requests_total{reporter="destination"}[5m]))
```

原因：每个请求在**两端**各记一次（source 一次、destination 一次）。但 `reporter="source"` 的那一份，`connection_security_policy` 字段一律是 `unknown`——因为源端不知道对端怎么看待这次连接。

【实测】数据对照：destination 侧 2.22 req/s 是 `mutual_tls`，source 侧 2.19 req/s 是 `unknown`。混在一起算，正好 50.9%，看起来像"只有一半加密了"，实际是 100%。

**这个坑最危险的地方是"看起来很像真的"**——50.9% 不是一个明显的错误值，很容易被当成"mTLS 没全生效"去排查半天。

**坑 3：`istio_tcp_connections_opened_total` 对 HTTP 服务没数据**

这个指标只统计 `protocol: TCP` 的代理连接。HTTP 服务的流量走的是 `istio_requests_total`，所以这个指标一直是 0。看板上放这个面板会一直显示"No data"。

【实测】已在看板中换成 **5xx 错误率面板**，更有价值。

### 3.12.4 看板部署

【实测】本环境看板 `istio-mesh-overview`（"Istio 服务网格总览"），10 个面板，3 个变量（cluster / namespace / workload）。

两个部署细节：

```bash
# ① 必须用 replace，不能 apply
kubectl create configmap grafana-dashboards \
  --from-file=... --dry-run=client -o yaml | kubectl replace -f -
```

原因：`apply` 会往 ConfigMap 写 `kubectl.kubernetes.io/last-applied-configuration` 注解，看板 JSON 有 16KB，7 个看板加起来超过 **256KB 注解上限**，直接报错。

```bash
# ② 改完必须重启 Grafana
kubectl -n monitoring rollout restart deploy/grafana
```

Grafana 11.3.0 的热加载不稳定，出现过"API 已更新但界面还是旧版"的情况，重启才稳定重读。

### 3.12.5 访问日志

配置在 2.4 的 `accessLogFile: /dev/stdout`。查日志：

```bash
kubectl -n dev-app logs <pod> -c istio-proxy --tail=50
```

**只查异常请求**：

```bash
kubectl -n dev-app logs <pod> -c istio-proxy --tail=200 | grep -v '" 200 '
```

**按 response_flags 查**：

```bash
# 上游连接失败
kubectl logs <pod> -c istio-proxy | grep ' UF '
# 上游超时
kubectl logs <pod> -c istio-proxy | grep ' UO '
# 故障注入（人为的，可忽略）
kubectl logs <pod> -c istio-proxy | grep ' FI '
```

### 3.12.6 分布式追踪

需要应用配合传 `x-b3-traceid` 等 header，或者用 `Telemetry` 对象开启：

```yaml
apiVersion: telemetry.istio.io/v1
kind: Telemetry
metadata:
  name: mesh-default
  namespace: istio-system
spec:
  tracing:
  - providers:
    - name: otel
    randomSamplingPercentage: 1.0
```

本环境有 otel-collector（7472 端口），但**未配置 tracing 链路**，这段是配置示例。

## 3.13 排障命令手册

这部分是日常最常用的，建议收藏。

### 3.13.1 配置到底生效了没

```bash
# 全量检查（静态分析）
istioctl analyze -A
istioctl analyze -n dev-app

# 看某个 Pod 的最终生效配置（最有用）
istioctl x describe pod <pod> -n dev-app

# 看某个 Service 的生效配置
istioctl x describe service maven-demo -n dev-app
```

`describe` 会把人话翻译出来：

```
Pod: maven-demo-xxx.dev-app
   Pod is STRICT, upstream is STRICT
   Service: maven-demo
      Port 8080/8080
      DestinationRule: maven-demo-canary for "maven-demo-canary.dev-app.svc.cluster.local"
         Traffic Policy TLS Mode: ISTIO_MUTUAL
         subsets: v1, v2
   VirtualService: maven-demo-canary
      8080:
         route to v1 weight 100
```

### 3.13.2 配置同步状态

```bash
istioctl proxy-status
```

| 状态         | 含义                               |
| ---------- | -------------------------------- |
| `SYNCED`   | 已同步                              |
| `NOT SENT` | istiod 没有配置要发给它（通常正常，比如没有 VS 匹配） |
| `STALE`    | 发过但没收到 ACK，代理可能有问题               |

**某个 Pod 一直 STALE 或者根本不在列表里**，说明它的 sidecar 没连上 istiod。查：

```bash
kubectl -n dev-app logs <pod> -c istio-proxy | grep -i "xds\|connect"
```

### 3.13.3 看 Envoy 实际配置

```bash
# 是不是 distroless？确认一下
kubectl -n dev-app exec <pod> -c istio-proxy -- ls /bin/sh
```

**⚠️ proxyv2 镜像是 distroless，没有 `sh`、没有 `curl`、没有 `wget`。**

【实测】直接 `kubectl exec ... -- curl` 会失败。要用 `pilot-agent` 提供的子命令：

```bash
# 正确的姿势
kubectl -n dev-app exec <pod> -c istio-proxy -- \
  pilot-agent request GET /config_dump

kubectl -n dev-app exec <pod> -c istio-proxy -- \
  pilot-agent request GET /clusters
```

或者用 `istioctl` 从外部看（更方便）：

```bash
istioctl proxy-config listener  <pod> -n dev-app
istioctl proxy-config route     <pod> -n dev-app
istioctl proxy-config cluster   <pod> -n dev-app
istioctl proxy-config endpoint  <pod> -n dev-app
istioctl proxy-config secret    <pod> -n dev-app
```

### 3.13.4 抓包

```bash
istioctl x authz check <pod> -n dev-app       # 检查授权策略为什么不通过
istioctl pc log <pod> -n dev-app --level debug  # 临时开 debug 日志
```

### 3.13.5 常见现象与原因对照

| 现象                     | 可能原因                                         | 排查                                               |
| ---------------------- | -------------------------------------------- | ------------------------------------------------ |
| Pod 只有 `1/1`           | 命名空间未打标签、或 Pod 在打标签前就创建了                     | `kubectl get ns dev-app --show-labels`，看 Pod AGE |
| `1/2 Running`（Init 卡住） | `istio-init` 没权限写 iptables                   | `kubectl logs <pod> -c istio-init`               |
| `1/2 CrashLoopBackOff` | sidecar 起不来，常见是资源不够或连不上 istiod               | `kubectl logs <pod> -c istio-proxy`              |
| 请求 503                 | 没有匹配的 VS，或 subset 标签选不到 Pod                  | `istioctl pc endpoint <pod>`，看 subset 是否有端点      |
| 请求 404                 | VS 的 hosts 没匹配上请求的 Host                      | `istioctl pc route <pod>` 看 route 配置             |
| 请求 403                 | AuthorizationPolicy 拦了                       | `istioctl x authz check <pod>`                   |
| 请求 500                 | 上游真错，或 `FI` 故障注入未清理                          | 看日志有没有 `FI`                                      |
| `UF` flag              | 上游连接失败（Pod 挂了、端口错）                           | `kubectl get endpoints`                          |
| `UO` flag              | 上游超时                                         | 看上游是否真慢                                          |
| 注入后 Pod 启动慢            | `holdApplicationUntilProxyStarts` 在等 sidecar | 正常行为，看 istiod 是否健康                               |
| `analyze` 报 IST0103    | 有 Pod 没注入（通常是旧 Pod）                          | 删 Pod 重建                                         |

## 3.14 资源与配额调优

sidecar 是"每个 Pod 一份"，在配额紧张的命名空间里会迅速吃光配额。

**计算方法**（本环境实例）：

```
ResourceQuota env-quota:
  limits.cpu: 4         # 4000m
  limits.memory: 4Gi
  requests.cpu: 2
  requests.memory: 2Gi
  pods: 20
```

每个 Pod 的 CPU limit 大致是：`业务 limit + sidecar limit`。默认 sidecar limit 是 2 核，如果业务 limit 是 500m，一个 Pod 就占 2500m——**两个 Pod 就没了**。

【实测】加了 v2 之后直接顶穿：

```
exceeded quota: env-quota, requested: limits.cpu=1, used: limits.cpu=3400m, limited: limits.cpu=4
```

（这里 `requested: limits.cpu=1` 是因为 sidecar 的 limit 是默认 1 核，不是 2 核——但已经不够了。）

**三个解法，按推荐度排序**：

**① 全局调小（推荐，一次解决所有）**

```yaml
values:
  global:
    proxy:
      resources:
        requests: {cpu: 10m, memory: 40Mi}
        limits:   {cpu: 200m, memory: 128Mi}
```

对绝大多数业务 Pod 够用。真正吃 CPU 的场景（高并发代理）再单独放开。

**② 单个 Pod 覆盖（精准）**

```yaml
metadata:
  annotations:
    sidecar.istio.io/proxyCPULimit: "300m"
    sidecar.istio.io/proxyMemoryLimit: "256Mi"
    sidecar.istio.io/proxyCPU: "50m"          # requests
    sidecar.istio.io/proxyMemory: "64Mi"
```

【实测】用了这个之后 `limits.cpu` 从 3400m 降到 **3100m**，v2 顺利起来。

**③ 减少 sidecar 数量**

- 不需要 L7 治理的命名空间不注入（比如纯数据库类工作负载；原 `mysql-ha` 命名空间已拆除）
- 用 `Sidecar` 对象限制配置范围（大集群能显著降内存）：

```yaml
apiVersion: networking.istio.io/v1
kind: Sidecar
metadata:
  name: dev-app-scope
  namespace: dev-app
spec:
  egress:
  - hosts:
    - "./*"                          # 只下发给同命名空间的服务
    - "istio-system/*"
```

100 个服务的大集群里，这个配置能把 sidecar 内存从 200Mi 降到 50Mi（因为它不用再维护全集群的服务发现表）。

**当前资源占用参考**（本环境空闲状态）：

| 组件                   | CPU | 内存   |
| -------------------- | --- | ---- |
| istiod               | 2m  | 72Mi |
| istio-ingressgateway | 2m  | 49Mi |
| 每个 sidecar           | 2m  | 53Mi |
| 节点整体                 | 5%  | 59%  |

---

# 附录

## A. 报错对照表

本环境实施过程中真实遇到的报错，按出现阶段排列。

### 安装阶段

**① `Error [IST0142] ... lower than the minimum version: 1.33`**

```
Error [IST0142] (Cluster) The Kubernetes Version "v1.32.13" is lower than the minimum version: 1.33
```

原因：Istio 1.32.1 要求 K8s ≥ 1.33。**注意 `install` 时只 warning 不阻断**，装完"看着正常"但属于假可用。
解法：降到 1.31.5，重新 `precheck` 通过后再装。

**② `at least one of the --revision ... --purge flags must be set`**

```
Error: at least one of the --revision (or --set revision), --filename or --purge flags must be set
```

原因：`istioctl uninstall -y` 单独用不行，必须指定范围。
解法：`istioctl uninstall -y --purge=false`（保留 CRD）或 `--purge`（全删）。

**③ `content digest sha256:...: not found`**

```
ctr: content digest sha256:abc123...: not found
```

原因：用 `ctr images tag` + `push` 转存多架构镜像，本地只有 amd64 的层，但推送的是 manifest list。
解法：改用 `skopeo copy --all` 或 `crane copy`，或者干脆不转存（本环境的选择）。

**④ `400 Bad Request / blob unknown to registry`**

```
ctr: failed to push ...: unexpected status code 400 Bad Request (body: {"errors":[{"code":"BLOB_UNKNOWN"...}]})
```

同上，加 `--platform linux/amd64` 仍不行，因为还是推 index。
附带后果：Harbor 里会残留 `library/istio/pilot`、`library/istio/proxyv2` 两个空仓库（artifacts=1 但 manifest 404），`DELETE` API 返回 404 删不掉，需要在 Harbor 界面上手工清。

**⑤ `no matches for kind "IstioOperator"`**

原因：`istioctl install` 不认带 `kind: IstioOperator` 的文件的某些字段，或 istioctl 版本与文件不匹配。
解法：确认 `istioctl version` 与配置文件里的目标版本一致。

### 注入阶段

**⑥ `exceeded quota: env-quota`**

```
Error from server (Forbidden): pods "maven-demo-v2-xxx" is forbidden:
exceeded quota: env-quota, requested: limits.cpu=1, used: limits.cpu=3400m, limited: limits.cpu=4
```

原因：sidecar 默认 CPU limit 太大，加上业务容器超了命名空间配额。
解法：`sidecar.istio.io/proxyCPULimit` annotation 单独压；或部署用 `strategy: Recreate` 避免 maxSurge 额外占配额。

**⑦ 新 Pod 把老 Pod 删了（副本数对不上）**

现象：v2 的 Pod 刚创建就被删，或者 v1 的副本数莫名变成 2。
原因：v2 用了和 v1 相同的 `app` 标签，被 v1 的 ReplicaSet 认领。
解法：v2 用不同的 `app` 值（`maven-demo-v2`），靠 `canary-group` 挂同一个 Service。

**⑧ `ImagePullBackOff: not found`**

```
Failed to pull image "...:1.0.65-1d1e2e2c3e6c": not found
```

原因：镜像 tag 猜错了（凭印象拼 commit hash）。
解法：去 Harbor 里查真实 tag，别猜。本环境真实值：`1.0.65-1125220f4d83`。

**⑨ `exec: "sh": executable file not found`**

```
OCI runtime exec failed: exec failed: unable to start container process:
exec: "sh": executable file not found in $PATH
```

原因：`proxyv2` 是 distroless 镜像，没有 shell。
解法：用 `kubectl exec <pod> -c istio-proxy -- pilot-agent request GET /config_dump`，或者 `istioctl proxy-config`。

**⑩ `Warning [IST0103] ... missing the Istio proxy`**

原因：命名空间打了注入标签，但已有 Pod 没重建。
解法：删 Pod 重建。**注意不要用 `rollout restart`**（会被 ArgoCD selfHeal 回滚）。

### 策略阶段

**⑪ `Warning: configured AuthorizationPolicy will deny all traffic to TCP ports`**

```
Warning: configured AuthorizationPolicy will deny all traffic to TCP ports under its scope
due to the use of only HTTP attributes in a DENY rule; it is recommended to explicitly specify the port
```

原因：DENY 规则只写了 HTTP 属性（如 `paths`），同工作负载上的 TCP 端口也会被拒。
解法：显式加 `operation.ports: ["8080"]`。
这个坑很隐蔽——数据库连不上，报"连接超时"，几乎不会有人想到是 HTTP 授权策略导致的。

**⑫ 加了 `attempts: 4` 但成功率没提升**

现象：50% 流量打到返回 500 的后端，加 4 次重试，成功率 57% → 54%。
原因：**Envoy 重试不跨 subset**，会回到同一个 cluster。
解法：用 `outlierDetection` 摘除坏实例，而不是加 retry。验证方法：看坏后端收到几个请求（无重试=1，有重试=5）。

**⑬ 配了 `timeout: 1s` 但等满 3 秒才返回**

原因：`fault.delay` 在 router filter 之前注入，`timeout` 从 router 开始计时，delay 不被计入。
解法：要测 timeout 必须用真慢的上游（应用 sleep），不能用 fault.delay 模拟。

**⑭ `date: invalid option -- %N`**

```
date: invalid option -- %N
```

原因：busybox 的 `date` 不支持纳秒格式。
解法：计时用秒级（`date +%s`），或用 `wget` 自带的 `-T` 超时。

### 监控阶段

**⑮ `server returned HTTP status 404 Not Found`（Prometheus target down）**

原因：按 `prometheus.io/scrape=true` 过滤，把 `otel-collector`（7472）和 `istiod`（15014）也抓了，但它们没有 `/stats/prometheus`。
解法：加 `__meta_kubernetes_pod_annotation_sidecar_istio_io_status` 存在性过滤。target 从 7 个降到 3 个。

**⑯ `yaml.parser.ParserError: expected <block end>, but found '-'`**

原因：`prometheus.yml` 的 job 缩进是 **2 空格**，追加时用了 4 空格。
解法：对齐 `scrape_configs:` 下已有的 job 缩进。

**⑰ 改完 ConfigMap 后 target 数不更新**

原因：kubelet 同步卷有延迟，立刻 reload 用的是旧配置。
解法：`kubectl apply` → `sleep 60` → `POST /-/reload`。

**⑱ `resource name may not be empty`**

原因：用 python 处理 ConfigMap YAML 时把 `metadata` 整个 pop 掉了。
解法：保留 metadata，或用 `kubectl replace`。

**⑲ 看板 ConfigMap `apply` 失败（注解超限）**

原因：`kubectl apply` 会写 `last-applied-configuration` 注解，7 个看板 JSON 超过 256KB 上限。
解法：用 `kubectl replace -f -`。

**⑳ 证书剩余时间显示 -57 年**

原因：`istio_agent_cert_expiry_seconds` 已经是**剩余秒数**，再减 `time()` 就成了负数。
解法：直接除以 3600 得小时数，不要减 `time()`。

**㉑ mTLS 占比只有 50.9%**

原因：混入了 `reporter="source"` 的数据，源端的 `connection_security_policy` 一律是 `unknown`。
解法：加 `reporter="destination"` 过滤，才是真实的 100%。

**㉒ `istio_tcp_connections_opened_total` 一直 no data**

原因：这个指标只统计 `protocol: TCP` 的连接，HTTP 服务走 `istio_requests_total`。
解法：换成请求速率或错误率面板。

## B. 命令速查

### 安装与版本

```bash
istioctl version                          # 三处版本
istioctl x precheck                       # 装前必跑
istioctl install -y -f values.yaml        # 安装
istioctl upgrade -f values.yaml           # 升级
istioctl uninstall -y --purge=false       # 卸载（保留 CRD）
istioctl manifest generate -f values.yaml # 只生成清单不安装
istioctl profile list                     # 可用 profile
istioctl profile dump default             # 看 profile 默认值
```

### 注入

```bash
kubectl label ns dev-app istio-injection=enabled --overwrite
kubectl label ns dev-app istio-injection-                       # 取消
kubectl label ns dev-app istio.io/rev=1-31-5 --overwrite        # 按 revision
kubectl -n dev-app delete pod -l app=maven-demo                 # 重建（不用 rollout restart）
istioctl tag list                                               # 查 revision
```

### 查看配置

```bash
istioctl proxy-status                                    # 同步状态
istioctl proxy-config listener  <pod> -n dev-app         # LDS
istioctl proxy-config route     <pod> -n dev-app         # RDS
istioctl proxy-config cluster   <pod> -n dev-app         # CDS
istioctl proxy-config endpoint  <pod> -n dev-app         # EDS
istioctl proxy-config secret    <pod> -n dev-app         # 证书
istioctl x describe pod <pod> -n dev-app                 # 人话版配置
istioctl x describe service maven-demo -n dev-app
istioctl analyze -A                                      # 静态检查
istioctl x authz check <pod> -n dev-app                  # 授权为什么不通过
```

### Envoy 内部（distroless 用这个）

```bash
kubectl -n dev-app exec <pod> -c istio-proxy -- pilot-agent request GET /config_dump
kubectl -n dev-app exec <pod> -c istio-proxy -- pilot-agent request GET /clusters
kubectl -n dev-app exec <pod> -c istio-proxy -- pilot-agent request GET /stats
kubectl -n dev-app exec <pod> -c istio-proxy -- pilot-agent request GET /server_info
```

### 日志

```bash
kubectl -n dev-app logs <pod> -c istio-proxy --tail=50
kubectl -n dev-app logs <pod> -c istio-proxy | grep -v '" 200 '    # 只看异常
kubectl -n dev-app logs <pod> -c istio-proxy | grep ' UF '          # 上游失败
kubectl -n dev-app logs <pod> -c istio-proxy | grep ' UO '          # 上游超时
kubectl -n dev-app logs <pod> -c istio-proxy | grep ' FI '          # 故障注入
```

### 本环境脚本

```bash
bash scripts/istio/800-install-istio.sh          # 版本门禁 + 下载 + 安装
bash scripts/istio/801-enable-injection.sh       # 注入 + 验证五件事
bash scripts/istio/802-enforce-strict-mtls.sh    # STRICT + 三方对照
bash scripts/istio/803-deploy-canary.sh up       # 起 v2 + 建 DR/VS
bash scripts/istio/803-deploy-canary.sh weight 50 50
bash scripts/istio/803-deploy-canary.sh fault abort
bash scripts/istio/803-deploy-canary.sh fault delay
bash scripts/istio/803-deploy-canary.sh retry
bash scripts/istio/803-deploy-canary.sh down     # 回滚
bash scripts/istio/804-verify-mesh.sh            # 12 项验收
bash scripts/istio/805-wire-monitoring.sh        # RBAC + job + 看板
```

## C. 术语表

| 术语                   | 全称 / 含义                                     |
| -------------------- | ------------------------------------------- |
| **服务网格**             | Service Mesh，处理服务间通信的基础设施层                  |
| **控制面**              | Control Plane，配置分发和证书签发，Istio 里是 istiod     |
| **数据面**              | Data Plane，真正搬流量的代理层，由一堆 Envoy 组成           |
| **sidecar**          | 边车，和业务容器同 Pod 的代理容器                         |
| **Envoy**            | Lyft 开源的 C++ L7 代理，Istio 数据面的实现             |
| **istiod**           | Istio 的控制面单二进制，合并了 Pilot/Citadel/Galley     |
| **xDS**              | Envoy 的动态配置发现协议族（LDS/RDS/CDS/EDS/SDS）       |
| **LDS**              | Listener Discovery Service，下发监听器配置          |
| **RDS**              | Route Discovery Service，下发 HTTP 路由配置        |
| **CDS**              | Cluster Discovery Service，下发上游集群配置          |
| **EDS**              | Endpoint Discovery Service，下发集群端点列表         |
| **SDS**              | Secret Discovery Service，下发证书和私钥            |
| **ADS**              | Aggregated Discovery Service，五类配置合并下发       |
| **subset**           | 子集，DestinationRule 里按 Pod 标签划分的服务版本分组       |
| **mTLS**             | mutual TLS，双向 TLS，双方都出示证书                   |
| **SPIFFE**           | 安全身份框架，Istio 用它定义工作负载身份                     |
| **PERMISSIVE**       | 同时接受明文和 mTLS 的模式                            |
| **STRICT**           | 只接受 mTLS 的模式                                |
| **SDS 证书**           | 由 istiod CA 签发、绑定 SPIFFE 身份的工作负载证书          |
| **iptables 重定向**     | istio-init 写入的规则，把流量转给 Envoy 端口             |
| **istio-init**       | initContainer，负责写 iptables 规则后退出            |
| **istio-cni**        | 用 DaemonSet 代替 initContainer 写 iptables，免特权 |
| **response_flags**   | Envoy 访问日志里标记异常原因的短码（UF/UO/NR/FI 等）         |
| **outlierDetection** | 异常点检测，自动摘除持续失败的实例                           |
| **connectionPool**   | 连接池限制，过载保护用                                 |
| **mirror**           | 流量镜像，复制请求给影子版本，响应丢弃                         |
| **canary**           | 金丝雀，小流量先验证新版本                               |
| **ambient mode**     | 无 sidecar 模式，L4 用节点级 ztunnel，L7 用 waypoint  |

## D. 本环境现状与边界

**已接入网格**：`dev-app`（`maven-demo` v1 + v2、`nettest`、`demo-nginx` 部分）

**未接入**：`test-app`、`prod-app`（有意保持原样）、`dev-app` 里两个 Argo Rollouts 的 `demo-nginx`

**刻意保留的设计**：

- `svc/maven-demo` 的 selector 仍是 `app: maven-demo`，只指向 v1，线上流量未被灰度影响
- `prod-app` 完全没动（未注入、仍明文），接入需要先评估配额和外部调用方改造
- `maven-demo-v2` 和 `nettest` 仍在运行，作为后续演练的现成环境

**已知未清理**：Harbor 里 `library/istio/pilot`、`library/istio/proxyv2` 两个空仓库（manifest 404，API 删不掉，需界面手工清）

**未验证的部分**（文中已逐处标注）：HTTPS 网关、JWT 授权、ServiceEntry 出口管控、分布式追踪、ambient 模式

---

*本文档的实测数据来自 `pxe-boot-test-1` 集群（K8s v1.32.13 / Istio 1.31.5）2026-12-10 的运行记录。配置清单见 `manifests/istio/`，自动化脚本见 `scripts/istio/`。*
