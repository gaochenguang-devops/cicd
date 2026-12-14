---
title: Jaeger 分布式追踪：部署与使用手册
service: jaeger
type: install
env: [dev, test, prod]
version: 2.23.0
status: active
owner: Morning
updated: 2026-12-13
---

# Jaeger 分布式追踪：部署与使用手册

> 环境：单节点 K8s `pxe-boot-test-1`（Rocky Linux 10.2 / K8s v1.32.13 / 16C 31GiB）
> 部署时间：2026-12-10
> 版本：Jaeger **v2.23.0**（2026-11-05 发布，当前最新稳定版）
> 本文所有命令、输出、数字均来自实测，不是示意图。

---

## 0. 这篇文档解决什么问题

前面已经把这套环境的**指标**（Prometheus + Grafana + Thanos）和**日志**（Loki + OTel Collector）都拉起来了。可观测性的三根柱子还差最后一根——**链路追踪（traces）**。

差这一根带来的具体问题：

- 一个接口变慢了，指标告诉你"慢"，日志告诉你"没报错"，但**不知道这 300ms 花在哪个下游调用上**
- 跨服务调用出问题，只能靠 grep 日志拼时间线，靠 `traceId` 串起来的完整链路完全没有
- 面试聊"你们怎么做链路追踪"，只能答"看日志"

装完 Jaeger 后你能做到：

- 输入一个 `traceId`，看到请求经过的每一跳、每一跳的耗时、每一跳的参数（SQL 语句、HTTP 状态码、缓存命中）
- 按服务 + 时间范围翻查历史链路
- 从"某接口 P99 突然翻倍"一路下钻到"是那条 `SELECT * FROM orders` 慢了"

---

## 1. 一页看懂：当前部署形态

```
                    应用（Java/Go/Python/Node）
                              │  OTLP 4317(gRPC) / 4318(HTTP)
                              ▼
        ┌─────────────────────────────────────────────┐
        │  monitoring/otel-collector  (DaemonSet)     │
        │  metrics ──→ Prometheus                     │
        │  logs    ──→ Loki                           │
        │  traces  ──→ otlp/jaeger ──┐                │
        └────────────────────────────┼────────────────┘
                                     ▼
                       tracing/jaeger (v2.23.0, 1 副本)
                       收 OTLP → 写 Badger → 供 UI 查询
                                     │
                    ┌────────────────┴─────────────────┐
                    ▼                                  ▼
        http://192.168.200.12:30686        https://jaeger.corp.local
              (NodePort 直连)              (gateway 反代，通配符证书)
```

集群里实际落地的对象：

| 对象 | 名称 | 说明 |
|---|---|---|
| Namespace | `tracing` | 独立命名空间，不和 monitoring 混 |
| ConfigMap | `tracing/jaeger-config` | key `config.yaml`，OTel Collector 格式 |
| PVC | `tracing/jaeger-badger` | 5Gi，StorageClass `longhorn`，实际卷 `pvc-bfa7d3a4-...` |
| Deployment | `tracing/jaeger` | 1 副本，`Recreate` 策略，镜像 `192.168.200.12:30090/library/jaeger:2.23.0` |
| Service | `tracing/jaeger` | ClusterIP `10.97.226.212`，端口 4317/4318/16686/16685/14250/14268/8888 |
| Service | `tracing/jaeger-ui` | NodePort，16686 → **30686** |
| 网关站点 | `jaeger.corp.local` | gateway 的 `gateway-nginx-conf` 里新增一个 server 块 |

实测资源占用（`kubectl -n tracing top pod`）：

```
NAME                      CPU(cores)   MEMORY(bytes)
jaeger-85d8bf498b-p4cf7   8m           70Mi
```

空载时 8 毫核 / 70Mi。配额是 requests `200m/512Mi`、limits `500m/1Gi`。

---

## 2. 选型：为什么是 Jaeger v2 单副本，不是 v1 / 不是 Operator

这三个决定都是有依据的，不是随手选的。

### 2.1 为什么用 v2 而不是 v1

**Jaeger v1 已经停止演进**，官方把 v1 的架构合并进了 OpenTelemetry Collector——v2 本质上是"预装了 `jaeger_storage` / `jaeger_query` 两个扩展的 OTel Collector 发行版"。

直接后果，配 v1 的老教程会全部对不上：

| | v1 的写法 | v2 的写法 |
|---|---|---|
| 启动参数 | `--storage.type=badger --badger.directory-key=/data/keys` | `--config /etc/jaeger/config.yaml` |
| 存储配置 | 命令行参数 | yaml 里 `extensions.jaeger_storage` |
| 采集配置 | 全靠环境变量 | yaml 里 `receivers` / `processors` / `exporters` |
| 健康检查 | `--health-check-http-port=14269` | `extensions.healthcheckv2`，默认 13133 |

**如果照着网上的 v1 教程装 v2，第一步就会卡在"参数不认识"。** 本文全部命令按 v2 写。

### 2.2 为什么不用 Jaeger Operator

Jaeger Operator 项目已 **EOL**（官方随 v1 一起停止维护，转向 OTel Operator）。集群里虽然 `cert-manager v1.21.3` 三副本健康（Operator 依赖它签 webhook 证书），但装一个 EOL 的 Operator 只会给以后埋雷。

单副本场景本来也不需要 Operator——Operator 的价值是多副本编排、自动扩缩、存储后端切换，这里一个都不需要。

### 2.3 为什么是单副本 all-in-one

Jaeger v2 的 collector / query / storage 三部分在二进制里是同一进程里的不同扩展，拆成三个 Deployment 的收益是"采集和查询各自扩容"，代价是：

1. **Badger 是嵌入式库，只能被一个进程独占挂载**（用 `LOCK` 文件加排他锁），拆开也没法共享存储
2. **单节点 8 核的 CPU requests 已经用了 92%**（下面细说），多拆一个 Pod 就多付一份基础开销
3. 教学/预发量级（每天几万到几十万 span）单副本完全够

真要上生产规模，正确路径是 **Badger 换 Cassandra/Elasticsearch + collector 独立多副本**，那是另一套方案，不在本文范围。

---

## 3. 部署前必须知道的三个约束

### 约束一：CPU requests 几乎见底

部署前实测：

```
cpu                7230m (90%)    41200m (515%)
memory             12896Mi (40%)  42920Mi (133%)
```

8 核里只剩 **770m** 可分配。所以 Jaeger 的 requests 只能压到 `200m`——再大就 Pending。

部署后变成 `7430m (92%)`。**这是这套集群当前最紧的资源，后续再装组件必须先 `kubectl describe node` 看一眼。**

### 约束二：集群里已经有一套 OTel Collector，不能另起炉灶

`monitoring/otel-collector` 是 DaemonSet（hostNetwork），三条管道原来只有两条：

```yaml
pipelines:
  metrics: [hostmetrics, kubeletstats, otlp] → [prometheus]
  logs:    [filelog, otlp]                   → [otlphttp/loki]
  # traces 暂不建管道：当前没有应用埋点，也没有 Tempo/Jaeger 后端。
```

配置里**原作者（就是 43 小时前的我们）留了注释**，写明接入时该加什么。本文就是按那句注释把 traces 管道建起来，出口指向 Jaeger。

### 约束三：镜像必须走 Harbor

节点虽然配了 containerd 的 `registry.mirrors."docker.io"`（`crictl pull hello-world` 验证过能通），但本环境的规矩是**所有组件镜像统一转存到 Harbor `192.168.200.12:30090/library/`**，避免以后公网通道抖动导致重装失败。

已确认可用的工具：`podman`（`/usr/bin/podman`）、`crictl`、`ctr`；**没有** nerdctl / docker / skopeo。

---

## 4. 第一步：镜像进 Harbor

### 4.1 取 Harbor 管理员口令

```bash
kubectl -n harbor get secret harbor-core \
  -o jsonpath='{.data.HARBOR_ADMIN_PASSWORD}' | base64 -d; echo
```

预期：输出 16 位口令（本文不记录明文）。

### 4.2 登录 → 拉取 → 打标 → 推送

```bash
PW=$(kubectl -n harbor get secret harbor-core -o jsonpath='{.data.HARBOR_ADMIN_PASSWORD}' | base64 -d)

echo "$PW" | podman login 192.168.200.12:30090 -u admin --password-stdin --tls-verify=false
podman pull docker.io/jaegertracing/jaeger:2.23.0
podman tag  docker.io/jaegertracing/jaeger:2.23.0 192.168.200.12:30090/library/jaeger:2.23.0
podman push 192.168.200.12:30090/library/jaeger:2.23.0 --tls-verify=false
```

实测输出（关键行）：

```
Login Succeeded!
Copying config sha256:d8dac2a2526477f12f21f193e656347afb88ea58ff76a95f9b1c7fbb8966dbf1
Writing manifest to image destination
```

### 4.3 验证

```bash
podman images | grep jaeger
```

预期：

```
192.168.200.12:30090/library/jaeger:2.23.0  123 MB
docker.io/jaegertracing/jaeger:2.23.0       123 MB
```

再从 containerd 侧验证一次 kubelet 能不能拉到（这一步才是真正决定 Pod 能否启动的）：

```bash
crictl pull 192.168.200.12:30090/library/jaeger:2.23.0
```

预期：`Image is up to date for sha256:d8dac2a2...`

> ⚠️ **不要用 `curl https://192.168.200.12:30090/api/v2.0/projects` 判断 Harbor 状态**。本环境的 shell 里这个请求稳定返回 `status=000`/空（curl 对该端口的 API 路径不通），但 `podman push` 是成功的。**以 podman 的返回码为准。**

---

## 5. 第二步：部署

### 5.1 清单三个文件

`manifests/tracing/` 下：

| 文件 | 内容 |
|---|---|
| `00-namespace.yaml` | 命名空间 |
| `10-jaeger-config.yaml` | ConfigMap，Jaeger 的 config.yaml（最关键，见第 7 章逐段解析） |
| `20-jaeger.yaml` | PVC + Deployment + 两个 Service |

上传到服务器：

```bash
mkdir -p /root/gw-manifests/tracing
# 从 cicd/manifests/tracing/ 上传三个 yaml 到上面这个目录
sed -i 's/\r$//' /root/gw-manifests/tracing/*.yaml   # Windows 上传的 CRLF 必须清
```

> **CRLF 是必须处理的坑**：Windows 写的 yaml 带着 `\r`，kubectl 虽然多数情况下能解析，但 ConfigMap 里的 `config.yaml` 被 Jaeger 读时会因为行尾 `\r` 出现各种诡异解析错误。`sed` 一行清掉最省事。

### 5.2 一键部署

```bash
bash /root/gw-scripts/631-jaeger-install.sh install
```

脚本做的事情（也是你手工要做的顺序）：

```bash
kubectl apply -f 00-namespace.yaml
kubectl apply -f 10-jaeger-config.yaml
kubectl apply -f 20-jaeger.yaml
kubectl -n tracing rollout status deploy/jaeger --timeout=300s
```

### 5.3 实测输出

```
=== 1. 命名空间 ===
namespace/tracing created
tracing   Active   0s

=== 2. 配置 + 存储 + 工作负载 ===
configmap/jaeger-config created
persistentvolumeclaim/jaeger-badger created
deployment.apps/jaeger created
service/jaeger created

=== 3. 等 PVC 绑定 ===
NAME            STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS
jaeger-badger   Bound    pvc-bfa7d3a4-c153-4e45-8129-2daed2b7a1e7   5Gi        RWO            longhorn

=== 4. 等 Pod 就绪 ===
deployment "jaeger" successfully rolled out

=== 5. 结果 ===
NAME                          READY   STATUS    RESTARTS   AGE   IP              NODE
pod/jaeger-685b6c4f46-bjwd2   1/1     Running   0          19s   10.244.150.66   pxe-boot-test-1

NAME             TYPE        CLUSTER-IP      PORT(S)
service/jaeger   ClusterIP   10.97.226.212   4317/TCP,4318/TCP,16686/TCP,16685/TCP,14250/TCP,14268/TCP,8888/TCP
service/jaeger-ui NodePort  10.109.188.82   16686:30686/TCP
```

从 apply 到 Running 一共 **19 秒**（镜像已在 containerd 缓存里）。

---

## 6. 第三步：验收（8 项）

```bash
bash /root/gw-scripts/631-jaeger-install.sh verify
```

会依次验证 8 项，**全部是通过项**才算装好：

| # | 检查项 | 含义 | 实测 |
|---|---|---|---|
| 1 | Pod 就绪 + PVC Bound | 基础设施到位 | PASS，5Gi |
| 2 | `13133/status` 返回 `healthy:true` | 进程活着 | PASS |
| 3 | Badger 目录是 `/badger/keys`（不是 `/tmp/badger*`） | **数据真的落在 PVC 上** | PASS |
| 4 | 注入一条 trace | 写入通路 | `SENT` |
| 5 | 从 API 查回这条 trace | 读取通路 | `{"services":["jaeger-verify", ...]}` |
| 6 | NodePort UI 200 | 浏览器入口 | `200` |
| 7 | `8888/metrics` 有 `otelcol_*` 指标（实测 59~62 条，随业务量浮动） | 自身指标暴露 | PASS |
| 8 | 重启后数据仍在（手动） | 持久化 | 见第 11 章 |

**第 3 项是最容易翻车的一项**，单独说明：

Badger 有个 `ephemeral` 参数，**默认 `true`**。默认状态下它会自己 `MkdirTemp` 到 `/tmp/badger<随机数>`，容器一重启数据全没，而日志里一切正常——不主动检查根本发现不了。

正确姿势：配置里显式写 `ephemeral: false`，然后**用日志确认实际目录**：

```bash
kubectl -n tracing logs -l app=jaeger --tail=200 | grep -oE '"Dir":"[^"]*"' | head -1
```

预期：`"Dir":"/badger/keys"`（不是 `/tmp/...`）

---

## 7. 配置逐段详解

`10-jaeger-config.yaml` 是整个部署的核心。Jaeger v2 用的是 OTel Collector 的配置模型，四段结构：

```
receivers（数据进来）→ processors（加工）→ exporters（数据出去）
                    ↑
             service.pipelines 把它们串起来
             extensions 提供存储/查询/健康检查等"非管道"能力
```

### 7.1 service 段：入口登记

```yaml
service:
  extensions: [jaeger_storage, jaeger_query, healthcheckv2]
  pipelines:
    traces:
      receivers: [otlp, jaeger]
      processors: [batch]
      exporters: [jaeger_storage_exporter]
```

- **`extensions` 里没登记的扩展不会启动**，哪怕下面配置写了一大段。这是新手最常见的"配了没效果"。
- **两个 receiver 并存是故意的**：`otlp` 接现代应用（OTel SDK / Collector），`jaeger` 接老 `jaeger-client` SDK（14250 gRPC / 14268 HTTP）。老应用不用改代码也能接。

### 7.2 jaeger_storage：存储后端（最关键的 5 行）

```yaml
extensions:
  jaeger_storage:
    backends:
      badger_store:
        badger:
          ephemeral: false          # ← 不加这行，数据写 /tmp，重启即丢
          directories:
            keys: /badger/keys      # 索引（LSM 树）
            values: /badger/values  # 原始 span（value log）
```

`ephemeral: false` 是全文最不能省的一行。

### 7.3 jaeger_query：UI 和数据源

```yaml
  jaeger_query:
    storage:
      traces: badger_store          # trace 从哪读
      metrics: prometheus_store     # SPM/耗时图从哪读
```

### 7.4 metric_backends：让 UI 能画"请求速率"图

```yaml
    metric_backends:
      prometheus_store:
        prometheus:
          endpoint: http://prometheus.monitoring.svc.cluster.local:9090
          normalize_duration: true
```

指向集群里现成的 Prometheus。连不上只影响 UI 上那几个统计图，**不影响 trace 查询本身**，所以可以放心配。

### 7.5 receivers：四个端口分别接什么

```yaml
receivers:
  otlp:
    protocols:
      grpc: { endpoint: 0.0.0.0:4317 }
      http: { endpoint: 0.0.0.0:4318 }
  jaeger:
    protocols:
      grpc:       { endpoint: 0.0.0.0:14250 }
      thrift_http: { endpoint: 0.0.0.0:14268 }
```

### 7.6 exporters 与 processors

```yaml
processors:
  batch:
    timeout: 5s
    send_batch_size: 512

exporters:
  jaeger_storage_exporter:
    trace_storage: badger_store     # 名字必须和上面 backends 下的 key 完全一致
```

`batch` 的作用是把零散 span 攒成批再写 Badger，减少 LSM 落盘次数。5s/512 是单机低流量下的折中。

### 7.7 Deployment 里的三个非默认决策

**① `strategy: Recreate`（不能是 RollingUpdate）**

Badger 用 `LOCK` 文件做独占锁。滚动更新会"先起新 Pod 再停旧 Pod"，新 Pod 抢不到锁直接 CrashLoop：

```
Cannot acquire directory lock on "/badger/keys".
Another process is using this Badger database. err: resource temporarily unavailable
```

这个错**在验证阶段真实踩到过**（当时是有两个 podman 容器同时挂同一个目录）。所以策略必须 Recreate。

**② initContainer 做 chown**

Jaeger 官方镜像以 **uid 10001** 运行（`Config.User = "10001:10001"`），而 Longhorn 新建的卷属主是 `root:root`。不先改属主会报：

```
Cannot write pid file "/badger/keys/LOCK" err: permission denied
```

处理方式是 initContainer 用集群里已有的 `nginx:1.27-alpine` 当工具箱（不必再引一个 busybox 镜像）：

```yaml
initContainers:
  - name: fix-perms
    image: 192.168.200.12:30090/library/nginx:1.27-alpine
    command: ["sh", "-c", "mkdir -p /data/keys /data/values && chown -R 10001:10001 /data"]
    securityContext: { runAsUser: 0 }
```

同时 Pod 级别加 `securityContext.fsGroup: 10001` 做第二道保险。

**③ 探针打 13133 `/status` 而不是 16686**

`16686` 是 UI，启动早期可能已经返回 200 但存储还没就绪；`13133/status` 返回的是真实的组件健康状态：

```json
{"start_time":"...","healthy":true,"status":"StatusOK","attributes":{}}
```

`startupProbe` 给 60 秒宽限（Badger 首次打开要回放 WAL）。

---

## 8. 三个访问入口

| 入口 | 地址 | 用途 | 备注 |
|---|---|---|---|
| NodePort | `http://192.168.200.12:30686` | 快速验证、内网直连 | 不需要 DNS |
| 域名 | `https://jaeger.corp.local` | 日常使用 | 走 gateway，通配符证书 |
| 集群内 | `jaeger.tracing.svc.cluster.local:4317` | 应用上报 | gRPC；HTTP 用 4318 |

### 8.1 为什么要拆成两个 Service

```yaml
service/jaeger      ClusterIP  10.97.226.212   4317,4318,16686,16685,14250,14268,8888
service/jaeger-ui   NodePort   10.109.188.82   16686:30686
```

因为 **NodePort 类型下每个 port 都会被额外分配一个宿主端口**。如果直接把主 Service 设成 NodePort，等于把 4317/4318/14250/14268/8888 全部捅到宿主机上——实测第一次部署就自动占了 30922/31390/32497/31780/32206/32097 六个端口。拆开只暴露 UI 的 30686，是更干净的做法。

### 8.2 域名：走 gateway 反代

```bash
bash /root/gw-scripts/633-jaeger-domain.sh apply
```

脚本做四件事：

1. 备份现有 `gateway-nginx-conf` 到 `/root/jaeger-domain-backup/`
2. 在 `# 未匹配的域名`（default_server 锚点）之前插入 `jaeger.corp.local` 的 server 块，后端取 `svc/jaeger` 的 ClusterIP
3. **起一个临时 Pod 跑 `nginx -t` 做语法自检**，通过才往下走
4. `rollout restart deploy/gateway` 并验证

**为什么必须重启**：gateway 的 `nginx.conf` 是用 `subPath` 挂进容器的。subPath 的本质是 bind mount 一个具体文件，**不参与 ConfigMap 的软链更新机制**——CM 改了、卷里软链指向新目录了，容器里 bind 住的还是老 inode。只改 CM 不重启，nginx 永远看旧配置。这个坑前面接 Rancher 域名时已经踩过一次。

插入的块（节选）：

```nginx
server {
    listen 443 ssl;
    server_name jaeger.corp.local;
    ssl_certificate     /etc/nginx/tls/tls.crt;
    ssl_certificate_key /etc/nginx/tls/tls.key;
    set $backend 10.97.226.212:16686;      # svc jaeger.tracing:16686 (http)
    proxy_read_timeout    120s;            # 查大时间范围时后端要扫 Badger
    proxy_send_timeout    120s;
    location = /healthz { access_log off; return 200 "ok\n"; }
    location / { proxy_pass http://$backend; }
}
```

比 Rancher 那个块简单：Jaeger 16686 是纯 HTTP，不需要 `proxy_ssl_server_name on`，也不需要关证书校验。

**语法自检那一步的坑**：临时 Pod 必须把 gateway 的三个卷（`conf` / `tls` / `auth`）都挂上。只挂 `conf` 会报

```
[emerg] cannot load certificate "/etc/nginx/tls/tls.crt": BIO_new_file() failed ...
```

——那不是配置写错，是自检环境缺证书文件。加长超时也一样要挂。

### 8.3 域名验证

```bash
curl -sk --resolve jaeger.corp.local:443:192.168.200.210 https://jaeger.corp.local/ -o /dev/null -w '%{http_code}\n'
```

预期 `200`。证书覆盖确认：

```bash
echo | openssl s_client -connect 192.168.200.210:443 -servername jaeger.corp.local 2>/dev/null \
  | openssl x509 -noout -text | grep -A1 "Subject Alternative Name"
```

预期 SAN 里含 `DNS:*.corp.local`（`gateway-tls` 通配符证书，有效期至 2029-03-01）。

### 8.4 客户端 hosts

浏览器要能解析 `jaeger.corp.local`，在**访问方机器**的 hosts 里加一行：

```
192.168.200.210 jaeger.corp.local
```

- Windows：`C:\Windows\System32\drivers\etc\hosts`（需管理员）
- Linux：`/etc/hosts`

> 追加时注意：如果文件末尾没有换行符，`Add-Content` / `>>` 会把新记录和最后一行粘成一行。追加后务必 `tail -2` 看一眼。

---

## 9. 应用怎么接进来

有两条路，**推荐第一条**。

### 9.1 路线 A（推荐）：应用 → Collector → Jaeger

应用只知道一个地址：`otel-collector.monitoring.svc.cluster.local:4317`。

好处：

1. 后端换 Tempo / Jaeger / 云厂商，应用一行不用改
2. Collector 侧统一做 batch、`k8sattributes`（自动给每个 span 打上 pod/namespace 标签）、限流
3. 和现有 metrics/logs 共用一套 Collector，运维面只有一个

**这套管道已经接好了**（第 10 章），应用直接上报即可。

### 9.2 路线 B：应用直连 Jaeger

应用配 `jaeger.tracing.svc.cluster.local:4317`。少一跳，但换后端就得全改。适合临时验证。

### 9.3 各语言最小可用片段

**Java（零代码，-javaagent）**

```bash
# 启动参数
-javaagent:/opt/otel/opentelemetry-javaagent.jar

# 环境变量
OTEL_SERVICE_NAME=order-service
OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector.monitoring.svc.cluster.local:4317
OTEL_EXPORTER_OTLP_PROTOCOL=grpc
OTEL_TRACES_EXPORTER=otlp
OTEL_METRICS_EXPORTER=none        # 指标已有别的来源，别重复上报
OTEL_LOGS_EXPORTER=none
```

**Python**

```python
from opentelemetry import trace
from opentelemetry.sdk.resources import Resource
from opentelemetry.sdk.trace import TracerProvider
from opentelemetry.sdk.trace.export import BatchSpanProcessor
from opentelemetry.exporter.otlp.proto.grpc.trace_exporter import OTLPSpanExporter

provider = TracerProvider(resource=Resource.create({"service.name": "my-service"}))
provider.add_span_processor(BatchSpanProcessor(
    OTLPSpanExporter(endpoint="http://otel-collector.monitoring.svc.cluster.local:4317",
                     insecure=True)
))
trace.set_tracer_provider(provider)

tracer = trace.get_tracer(__name__)
with tracer.start_as_current_span("do-something"):
    pass
```

**Go**

```go
exp, _ := otlptracegrpc.New(ctx,
    otlptracegrpc.WithEndpoint("otel-collector.monitoring.svc.cluster.local:4317"),
    otlptracegrpc.WithInsecure(),
)
tp := tracesdk.NewTracerProvider(
    tracesdk.WithBatcher(exp),
    tracesdk.WithResource(resource.NewWithAttributes(
        semconv.SchemaURL, semconv.ServiceName("my-service"))),
)
defer tp.Shutdown(ctx)
otel.SetTracerProvider(tp)
```

**Node.js**

```js
const { NodeSDK } = require('@opentelemetry/sdk-node');
const { OTLPTraceExporter } = require('@opentelemetry/exporter-trace-otlp-grpc');

const sdk = new NodeSDK({
  serviceName: 'my-service',
  traceExporter: new OTLPTraceExporter({
    url: 'http://otel-collector.monitoring.svc.cluster.local:4317',
  }),
});
sdk.start();
```

**老 jaeger-client SDK（不改造）**：直接把 agent host 指到 `jaeger.tracing.svc.cluster.local`，端口 6831（UDP）/ 14268（HTTP）。v2 的 `jaeger` receiver 兼容。

### 9.4 手工验证上报通路

不用写代码，用 Jaeger 自己容器里的 `wget` 发一条（镜像自带 wget）：

```bash
kubectl -n tracing exec deploy/jaeger -c jaeger -- sh -c 'cat > /tmp/t.json <<JSON
{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"smoke-test"}}]},"scopeSpans":[{"scope":{"name":"manual"},"spans":[{"traceId":"5b8efff798038103d269b633813fc60c","spanId":"eee19b7ec3c1b174","name":"hello-span","kind":1,"startTimeUnixNano":"1765000000000000000","endTimeUnixNano":"1765000001500000000"}]}]}]}
JSON
wget -qO- --header="Content-Type: application/json" --post-file=/tmp/t.json http://127.0.0.1:4318/v1/traces && echo SENT'

# 查回来
kubectl -n tracing exec deploy/jaeger -c jaeger -- \
  wget -qO- http://127.0.0.1:16686/api/v3/services
```

预期服务列表里出现 `smoke-test`。

---

## 10. 把 traces 接进现有 Collector

### 10.1 原状

`monitoring/otel-collector-config` 里 `pipelines` 只有 metrics 和 logs，末尾留了注释说明 traces 该怎么加。

### 10.2 一键接入

```bash
bash /root/gw-scripts/634-wire-otel-traces.sh apply
```

脚本流程：备份 → 改配置（幂等）→ 写回 CM → **起临时 Pod 跑 `otelcol validate`** → 重启 DaemonSet → 验证。

### 10.3 加了什么

exporter（在 `exporters:` 段末尾）：

```yaml
  otlp/jaeger:
    endpoint: jaeger.tracing.svc.cluster.local:4317
    tls:
      insecure: true          # Jaeger 的 OTLP 口没开 TLS，不写会 x509 校验失败
    timeout: 10s
    retry_on_failure:
      enabled: true
      initial_interval: 5s
      max_interval: 30s
    sending_queue:
      enabled: true
      queue_size: 5000        # Jaeger 重启那几十秒，span 先进队列而不是直接丢
```

pipeline（替换掉原来那段注释）：

```yaml
    traces:
      receivers: [otlp]
      processors: [memory_limiter, k8sattributes, batch]
      exporters: [otlp/jaeger]
```

### 10.4 为什么 otlp receiver 被三条管道复用是安全的

这是最容易担心的一点：`otlp` receiver 同时挂在 metrics / logs / traces 三条管道下，会不会把日志也推给 Jaeger？

不会。**OTel 按信号类型分流**：同一个 receiver 收到的数据会按 `traces` / `metrics` / `logs` 分别送进对应管道。一条 metric 永远不会进 traces 管道。

### 10.5 验证三条管道都没坏

```
=== 3. 原有的 metrics 抓取没被打断 ===
  system_/kube_/container_ 指标条数: 1341
  metrics 管道正常

=== 4. 端到端：往 Collector 发一个 span ===
  POST 127.0.0.1:4318/v1/traces -> 200
  Jaeger services: {"services":["jaeger","jaeger-verify","otel-wire-test"]}
  >>> 打通：应用 → Collector → Jaeger 全链路正常

=== 5. logs 管道也没被打断 ===
  Loki labels: {"status":"success","data":["k8s_container_name","k8s_deployment_name",...]}
```

### 10.6 两个接线时踩到的坑

**坑 1：Collector 镜像是 distroless，`kubectl exec` 进不去**

```
OCI runtime exec failed: exec: "sh": executable file not found in $PATH
```

`otel/opentelemetry-collector-contrib` 里连 shell 都没有，所有"进容器发个包试试"的思路全部无效。

**替代方案**：这个 DaemonSet 开了 `hostNetwork`，4317/4318/8889 直接监听在节点上，所以从宿主机 `curl 127.0.0.1:4318` 就是打 Collector：

```bash
ss -tlnp | grep -E ':4317|:4318|:8889'
# LISTEN ... *:8889 ... users:(("otelcol-contrib",pid=...))
```

**坑 2：`otelcol validate` 因缺挂载/缺环境变量误报**

直接拿配置起临时 Pod 校验，会连续报两种**假错**：

```
Error: receivers::hostmetrics: invalid root_path: stat /hostfs: no such file or directory
Error: ... error with key "host.name" ... Either field "value", "from_attribute" ... must be specified
```

第一个是临时 Pod 没挂 `/hostfs`；第二个是 `resource/add_node` 里的 `${env:K8S_NODE_NAME}` 因为临时 Pod 没这个环境变量被展开成空串。

校验 Pod 必须**照抄 DaemonSet 的挂载和环境变量**：

```yaml
    env:
      - name: K8S_NODE_NAME
        valueFrom: { fieldRef: { fieldPath: spec.nodeName } }
    volumeMounts:
      - { name: cfg, mountPath: /etc/otel }
      - { name: hostfs, mountPath: /hostfs, readOnly: true }
      - { name: varlogpods, mountPath: /var/log/pods, readOnly: true }
```

> 顺带一个血的教训：shell 脚本里用**未加引号的 heredoc** 包 yaml，正文里如果出现 `${env:K8S_NODE_NAME}` 这种写法，shell 会去展开它。在 `set -u` 下直接 `env: unbound variable` 退出，kubectl 收到空输入报 `no objects passed to apply`。注释里也别写。

---

## 11. 持久化验证：重启不丢

这是 Badger + PVC 方案的价值所在，必须实测一次。

```bash
# 1. 记下当前 Pod 和一条 trace
kubectl -n tracing get pod -l app=jaeger
curl -s http://192.168.200.12:30686/api/v3/services

# 2. 重启
kubectl -n tracing rollout restart deploy/jaeger     # Recreate：先停后起
kubectl -n tracing rollout status deploy/jaeger --timeout=180s

# 3. 再查一次
curl -s "http://192.168.200.12:30686/api/v3/traces/<原来的 traceId>" | head -c 300
```

实测结果：

```
重启前 Pod: jaeger-685b6c4f46-bjwd2   → 查到 "operationName":"verify-span"
重启后 Pod: jaeger-85d8bf498b-p4cf7   → 仍然查到 "operationName":"verify-span"
>>> 结论：数据存活，Badger 持久化生效
```

启动速度（日志时间戳）：

```
12:03:28.619  Starting jaeger...
12:03:28.641  Everything is ready. Begin running and processing data.
```

**22 毫秒**。Badger 是 LSM 结构，冷启动只回放 WAL，不做全量索引重建，所以很快——这也是选它而不是 Elasticsearch 的一个实际好处。

---

## 12. UI 怎么用

### 12.1 搜索页

打开 `https://jaeger.corp.local`（或 `http://192.168.200.12:30686`），默认落在 Search。

![Jaeger 搜索页](../../../50-业务与组件/rancher/图片/jaeger-home.png)

左侧面板从上到下：

| 字段 | 说明 |
|---|---|
| Service | 必选。括号里是当前库里的服务数 |
| Span Name | 选完 Service 后才能选，限定某个操作名 |
| Attributes | 按标签过滤，格式 `http.status_code=500 error=true` |
| Lookback | 时间窗，默认 Last 1 hour |
| Min/Max Duration | 按耗时过滤，支持 `100ms` `1.2s` `500us` |
| Limit Results | 返回条数，默认 20 |

> **注意**：UI 是英文的，Jaeger v2 当前不提供中文语言包（不像 Rancher 有 `R_LOCALE`）。别在这上面花时间。

### 12.2 结果列表

选 `api-gateway` → Lookback `Last 1 hour` → 点 **Find Traces**。

![搜索结果](../../../50-业务与组件/rancher/图片/jaeger-search-result.png)

这张图能读到的东西：

- **顶部散点图**：横轴时间、纵轴耗时。点密集 = 请求量，点分散 = 有长尾。右上角几个高点是慢请求
- **Services 列**：`api-gateway(1) mysql(1) order-service(2) redis(1)`——一条链路碰了 4 个服务、5 个 span
- **Errors 列**：红框数字 = 这条链路里有几个 error span
- **Duration 条**：相对长度，一眼看出哪条明显偏慢

### 12.3 trace 详情（瀑布图）

点任意一行进详情。

![trace 瀑布图](../../../50-业务与组件/rancher/图片/jaeger-trace-detail.png)

顶部一行关键信息：

```
Trace Start  December 10 2026, 20:07:32.065
Duration     731ms
Services     4
Depth        5
Total Spans  7
```

左侧树形结构就是调用链，**缩进 = 调用层级**：

```
api-gateway     GET /api/v1/orders          [500] GET      731ms
├─ api-gateway  HTTP GET order-service                     643ms
│  └─ order-service  OrderService.listOrders   grpc        643ms
│     ├─ order-service  redis GET order:cache  redis         3.0ms
│     │  └─ redis       GET order:cache        redis         2.0ms
│     └─ order-service  mysql SELECT orders    mysql       321ms
│        └─ mysql       SELECT orders          mysql       317ms
```

**怎么读**：

- 每行右边的数字是**该 span 自己的耗时**，不是累计
- 父 span 的时间段包住子 span，条形的"空白部分"= 服务自身处理时间（不含下游）
- 红色 `500` 是 HTTP 状态码标签，error span 整行会标红
- 从上往下就是故障定位路径：**731ms 里有 643ms 花在 order-service，order-service 里 321ms 花在 MySQL**

### 12.4 span 详情面板

点某个 span 的**名字**（不是条形），下方展开详情。

![span 详情](../../../50-业务与组件/rancher/图片/jaeger-span-detail.png)

三个部分：

- **Attributes**：这个 span 自己带的标签。`http.method` `http.route` `http.status_code=500`——定位 500 的直接证据
- **Resource**：进程级标签。`service.name` `deployment.environment=prod`。接了 `k8sattributes` 之后这里还会多出 `k8s.pod.name` / `k8s.namespace.name`
- **SpanID + Copy**：跨系统对账时用，比如拿 spanId 去 Loki 查同一次调用的日志

---

## 13. 日常运维

### 13.1 常用命令

```bash
# 状态总览
bash /root/gw-scripts/631-jaeger-install.sh status

# 只看 Pod
kubectl -n tracing get pod -o wide

# 日志（过滤无关噪音）
kubectl -n tracing logs -l app=jaeger --tail=100 | grep -viE "badger.*INFO"

# 实时资源
kubectl -n tracing top pod

# 进容器（Jaeger 镜像是 alpine，有 sh）
kubectl -n tracing exec -it deploy/jaeger -c jaeger -- sh

# 健康状态
kubectl -n tracing exec deploy/jaeger -c jaeger -- \
  wget -qO- http://127.0.0.1:13133/status
```

### 13.2 改配置的正确姿势

```bash
kubectl -n tracing edit cm jaeger-config
kubectl -n tracing rollout restart deploy/jaeger     # 必须重启，配置是文件挂载
kubectl -n tracing rollout status deploy/jaeger
kubectl -n tracing logs -l app=jaeger --tail=30      # 看有没有解析错误
```

配置写错时 Jaeger 会**直接退出**（不是降级运行），Pod 会 CrashLoop，日志第一屏就能看到 `Error: ...`。

### 13.3 扩容存储

```bash
kubectl -n tracing patch pvc jaeger-badger -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'
```

Longhorn 支持在线扩容，`kubectl -n tracing get pvc -w` 看到 CAPACITY 变化即成功。

### 13.4 清理旧数据

Badger 没有内置 TTL。数据只增不减，涨到 5Gi 后写入会失败（日志报 `value log file size exceeded`）。

三个处理办法，从轻到重：

**① 定期重建（最简单，适合教学环境）**

```bash
kubectl -n tracing scale deploy/jaeger --replicas=0
kubectl -n tracing delete pvc jaeger-badger
kubectl apply -f /root/gw-manifests/tracing/20-jaeger.yaml   # PVC 会重建
kubectl -n tracing scale deploy/jaeger --replicas=1
```

**② 在 Collector 侧降采样，从源头少写**

在 `otel-collector-config` 的 traces 管道里、`batch` 之前插一个：

```yaml
processors:
  probabilistic_sampler:
    sampling_percentage: 10        # 只留 10%
```

**③ 换后端**（生产做法）：Badger → Cassandra / Elasticsearch，它们原生支持 TTL 和按时间删索引。

### 13.5 备份

Badger 必须在**进程停止**状态下复制才有意义（运行中复制会拿到不一致的 LSM 快照）：

```bash
kubectl -n tracing scale deploy/jaeger --replicas=0
kubectl -n tracing exec -it <任意 pod 挂了该 PVC 的> -- tar czf /tmp/badger.tgz -C / badger
# 或者直接用 Longhorn 的 Volume 快照（更推荐）
kubectl -n tracing scale deploy/jaeger --replicas=1
```

---

## 14. 排错手册

按"症状 → 原因 → 处置"组织，全部是本次部署真实遇到或验证过的。

### 14.1 `permission denied`，Badger 起不来

```
Cannot write pid file "/badger/keys/LOCK" err: open /badger/keys/LOCK: permission denied
```

**原因**：Jaeger 镜像以 uid `10001` 运行，Longhorn 新卷属主是 `root:root`。

**处置**：initContainer 里 `chown -R 10001:10001 /data`（清单已内置）。检查是否生效：

```bash
kubectl -n tracing exec deploy/jaeger -c jaeger -- ls -l /badger/keys
# 应该看到 10001 10001
```

### 14.2 数据跑到 `/tmp` 去了，重启就丢

```
"Dir":"/tmp/badger4168623483","ValueDir":"/tmp/badger4168623483"
```

**原因**：`badger.ephemeral` 默认 `true`，此时 `directories.keys/values` 被忽略。

**处置**：配置里显式 `ephemeral: false`。

### 14.3 升级/重启时新 Pod 起不来

```
Cannot acquire directory lock on "/badger/keys". Another process is using this Badger database
```

**原因**：策略不是 `Recreate`，新旧 Pod 同时挂同一个卷。

**处置**：

```bash
kubectl -n tracing get deploy jaeger -o jsonpath='{.spec.strategy.type}'   # 必须是 Recreate
kubectl -n tracing patch deploy jaeger -p '{"spec":{"strategy":{"type":"Recreate","rollingUpdate":null}}}'
```

### 14.4 Pod `Pending`

```bash
kubectl -n tracing describe pod -l app=jaeger | grep -A5 Events
```

两种可能：

- `0/1 nodes are available: Insufficient cpu` → CPU requests 不够了。当前节点已用 92%，把 requests 从 200m 降到 100m 再试
- `pod has unbound immediate PersistentVolumeClaims` → Longhorn 卷起不来，`kubectl -n longhorn-system get pods`

### 14.5 `jaeger.corp.local` 打不开

按顺序查：

```bash
# ① 解析在不在
nslookup jaeger.corp.local          # 客户端机器上跑

# ② gateway 里配置生效没有（关键：容器内的文件，不是 CM）
kubectl -n gateway exec deploy/gateway -- grep -c "server_name jaeger.corp.local" /etc/nginx/nginx.conf
# 0 = subPath 老文件，需要 rollout restart

# ③ 直连 VIP
curl -sk --resolve jaeger.corp.local:443:192.168.200.210 https://jaeger.corp.local/ -o /dev/null -w '%{http_code}\n'
```

### 14.6 UI 能开，但列表空的

```bash
kubectl -n tracing exec deploy/jaeger -c jaeger -- \
  wget -qO- http://127.0.0.1:16686/api/v3/services
```

- 返回 `{"services":["jaeger"]}` 只有一个 → 确实没有业务数据进来。检查应用侧 endpoint 和 Lookback 时间窗
- 返回一堆服务但 UI 空 → 浏览器缓存/时间窗不对，硬刷 `Ctrl+Shift+R`

### 14.7 `System Architecture` 显示 `No service dependencies found`

> **2026-12-14 更正**：本节旧结论「Badger 不支持依赖图，只能换 ES/Cassandra」是**错的**。
> 实测 Jaeger v2.23 的依赖图**不走 badger**，而是查 Prometheus 里的 servicegraph 指标。
> 只要 otel-collector 的 `servicegraph` connector 在产出、且**有真实流量**，图就有数据。
> 完整验证过程见 [`../10-运维/jaeger-运维手册.md`](../10-运维/jaeger-运维手册.md) 第 11 节。

**症状**：接口 200 但数据空。

```json
{"data":[],"total":0,"limit":0,"offset":0,"errors":null}
```

**两个原因，按顺序排查**：

**① 没有流量（最常见）**。依赖图的数据源是 `traces_service_graph_request_total`，
它是 servicegraph connector 基于 span 聚合出来的 **counter**。counter 序列只要 5 分钟
没有增量，Prometheus 就判它 stale 并删除；序列没了，图就是空的。

```bash
# 看序列还在不在
curl -s --get --data-urlencode 'query=count(traces_service_graph_request_total)' \
  http://10.98.134.245:9090/api/v1/query
# 返回 0 → 打一轮流量，90 秒后即可看到边
```

本环境已部署 `traffic-gen`（`otel-demo` 命名空间，每 30 秒打一轮真实业务请求）解决这个问题：

```bash
kubectl -n otel-demo get deploy traffic-gen          # 1/1 说明常驻流量在跑
kubectl -n otel-demo scale deploy traffic-gen --replicas=0   # 不要图了可以关掉
```

**② `jaeger_query.storage.metrics` 没配或指错**。依赖图虽然数在 Prometheus 里，
但 Jaeger 需要通过 `metric_backends` 连过去：

```yaml
extensions:
  jaeger_query:
    storage:
      traces: badger_store
      metrics: prometheus_store      # 少了这行，依赖图和 Monitor 都空
  jaeger_storage:
    metric_backends:
      prometheus_store:
        prometheus:
          endpoint: http://prometheus.monitoring.svc.cluster.local:9090
```

### 14.8 UI 里只有 `jaeger` 一个服务

`jaeger` 这个服务名是 Jaeger 自己的自监控 span（`service.telemetry.resource` 里配的）。只有它说明：

1. 没有真实应用接入，或
2. 应用接的是 Collector 但 traces 管道没接上 → `bash 634-wire-otel-traces.sh check`

### 14.9 时间对不上（差 8 小时）

容器内是 UTC，UI 显示的是**浏览器本地时区**。如果 UI 里 trace 时间和日志差 8 小时，先确认浏览器时区，再看应用侧 `startTimeUnixNano` 是不是写成了秒。

---

## 15. 已知限制（诚实清单）

| 限制 | 影响 | 变通 |
|---|---|---|
| Badger 无 TTL | 数据只增不减，5Gi 写满后写入失败 | 定期重建 / Collector 侧降采样 / 换后端 |
| 单副本 | Jaeger 重启期间（约 1 秒）trace 上报失败 | Collector 的 `sending_queue` 兜了 5000 批，基本无感 |
| Badger 单写者 | 不能水平扩 query | 教学量级够用 |
| UI 无中文 | 英文界面 | — |
| 没接 Grafana 数据源 | 不能在 Grafana 里查 trace、不能从日志跳 trace | 见下节，按需接 |

### 想接 Grafana 的话

`monitoring/grafana-datasource` 这个 CM 每个数据源是一个独立 key（现有 `loki.yaml`，里面已经预留了 `derivedFields` 的注释）。加一个 key `jaeger.yaml`：

```yaml
apiVersion: 1
datasources:
  - name: Jaeger
    uid: jaeger-main
    type: jaeger
    access: proxy
    url: http://jaeger.tracing.svc.cluster.local:16686
    editable: false
    jsonData:
      tracesToLogsV2:
        datasourceUid: loki-main
        spanStartTimeShift: '-1m'
        spanEndTimeShift: '1m'
        filterByTraceID: true
        filterBySpanID: false
```

然后 `kubectl -n monitoring rollout restart deploy/grafana`（Grafana 的 provisioning 默认不热加载，改完要重启）。

同时把 Loki 那边预留的 `derivedFields` 打开，日志里的 `trace_id` 就能点着跳 Jaeger，形成 **日志 ↔ 链路** 双向跳转。

---

## 16. 卸载

```bash
# 保留数据（默认）
bash /root/gw-scripts/631-jaeger-install.sh uninstall

# 连数据一起删
KEEP_DATA=0 bash /root/gw-scripts/631-jaeger-install.sh uninstall
```

如果同时想撤掉 Collector 里的 traces 管道：

```bash
bash /root/gw-scripts/634-wire-otel-traces.sh rollback
```

如果要撤掉域名：

```bash
bash /root/gw-scripts/633-jaeger-domain.sh rollback
```

顺带记得从客户端 hosts 里删掉 `jaeger.corp.local`。

---

## 17. 脚本索引

| 脚本 | 作用 | 子命令 |
|---|---|---|
| `scripts/tracing/631-jaeger-install.sh` | 部署 / 验收 / 卸载 | `check` `install` `verify` `status` `uninstall` |
| `scripts/gateway/632-add-jaeger-vhost.py` | 幂等插入 gateway server 块 | — |
| `scripts/tracing/633-jaeger-domain.sh` | 域名接入 | `apply` `verify` `rollback` |
| `scripts/tracing/634-wire-otel-traces.sh` | 接 Collector traces 管道 | `check` `apply` `verify` `rollback` |

清单文件：

```
manifests/tracing/
├── 00-namespace.yaml
├── 10-jaeger-config.yaml     # Jaeger 的 config.yaml（核心）
└── 20-jaeger.yaml            # PVC + Deployment + 2 个 Service
```

服务器上的部署位置：

```
/root/gw-manifests/tracing/        # 清单
/root/gw-scripts/631~634*          # 脚本
/root/jaeger-domain-backup/        # gateway CM 备份（每次 apply 一份带时间戳）
/root/otel-jaeger-backup/          # otel-collector CM 备份
```

---

## 18. 验收清单（照着打勾）

- [ ] `kubectl -n tracing get pod` → `1/1 Running`，RESTARTS 为 0
- [ ] `kubectl -n tracing get pvc` → `Bound`，5Gi
- [ ] `13133/status` → `"healthy":true`
- [ ] 日志里 `"Dir":"/badger/keys"`（不是 `/tmp`）
- [ ] `http://192.168.200.12:30686` → 200
- [ ] `https://jaeger.corp.local` → 200
- [ ] `curl .../api/v3/services` → 能看到业务服务名
- [ ] 发一条 trace → 能在 UI 里搜到
- [ ] `rollout restart` 后那条 trace 还在
- [ ] `8888/metrics` 有 `otelcol_*`
- [ ] Collector 的 `traces` 管道在 `pipelines` 里
- [ ] Collector 重启后 metrics（1341 条）和 logs（Loki label）都正常
- [ ] 节点 `Allocated resources` 的 cpu 没超过 100%

---

## 附：本次部署过程中的关键决策记录

| 决策点 | 选了 | 没选 | 理由 |
|---|---|---|---|
| 版本 | v2.23.0 | v1.x | v1 已停止演进，v2 是 OTel Collector 发行版 |
| 部署方式 | 裸 Deployment | Jaeger Operator | Operator 已 EOL |
| 形态 | 单副本 all-in-one | 三组件拆分 | Badger 单写者 + CPU 只剩 770m |
| 存储 | Badger + Longhorn 5Gi | 内存 | 内存重启丢数据，无法验证持久化 |
| 存储 | Badger + Longhorn 5Gi | Elasticsearch | 单节点 ES 至少 2C4G，装不下 |
| 接入路径 | 应用 → 现有 Collector → Jaeger | 应用直连 Jaeger | 后端可换，统一打 k8s 标签 |
| 对外暴露 | ClusterIP（2026-12-12 已把 NodePort 收敛为 ClusterIP） | 主 Service 直接 NodePort | 避免 6 个内部端口捅到宿主机 |
| 域名 | gateway 新增 vhost | ingress-nginx | 与现有站点（现 18 个）保持一致 |
| 更新策略 | Recreate | RollingUpdate | Badger LOCK 独占，滚动必崩 |
