---
title: Istio 服务网格
service: istio
type: install
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-11
---

# Istio 服务网格

单节点 K8s 上的 Istio 1.31.5 落地记录：控制面/数据面怎么装、`maven-demo` 怎么接进来、mTLS 怎么真正变成"强制"、灰度怎么切、监控怎么接。全部数字来自现场跑出来的结果，不是设计稿。

**一句话结论**：Istio 本身装起来只有 5 秒，真正花时间的是版本能不能对、配额够不够、指标能不能抓到 —— 这三件事各自踩了一次坑。

| 项目 | 值 |
| --- | --- |
| Istio 版本 | 1.31.5（client / control plane / data plane 一致） |
| 集群 | `pxe-boot-test-1` / 192.168.200.12 / K8s v1.32.13 / 单节点 16C 31GiB |
| 控制面 | `istiod` 1 副本 + `istio-ingressgateway` 1 副本 |
| 网关 VIP | `192.168.200.200`（MetalLB `corp-pool`） |
| 接入业务 | `dev-app/maven-demo`（sidecar 注入 + STRICT mTLS） |
| 灰度入口 | `svc/maven-demo-canary` → v1(1.0.64) / v2(1.0.65) |
| 监控 | Prometheus job `istio-mesh` + `istio-istiod`，Grafana 看板 `istio-mesh-overview` |

---

## 1. 版本：为什么是 1.31.5 而不是最新的 1.32.1

GitHub 上 1.32.1 是当时最新（2026-12-02 发布），按"用最新"的思路先装了 1.32.1，结果 `istioctl x precheck` 直接拦住：

```
Error [IST0142] (Cluster) The Kubernetes Version "v1.32.13" is lower than the minimum version: 1.33
```

install 时也有一条同样的警告，但只是 warning，强行装也能装完，控制面照样 Running。**问题在于这种"能跑"是假的**：Istio 1.32 用到了 1.33 才有的能力，后续升级或特定功能会突然炸。

处置：下载 `istioctl-1.31.5`，其 `x precheck` 返回 `✔ No issues found when checking the cluster`，然后覆盖安装。

```
WARNING: Istio is being downgraded from 1.32.1 to 1.31.5
```

降级可以直接用 `istioctl install -y -f` 覆盖（CRD 保留不删，旧 Pod 进 Terminating 后被替换）。**不要**单独跑 `istioctl uninstall -y`，它会报：

```
at least one of the --revision (or --set revision), --filename or --purge flags must be set
```

结论：**K8s 不到 1.33 就锁在 1.31.x**。`precheck` 必须当成硬门禁，不能当提示看。

---

## 2. 安装

### 2.1 安装配置

`manifests/istio/00-istiooperator.yaml`，profile 用默认，只针对单节点做四处收敛：

| 配置 | 值 | 为什么 |
| --- | --- | --- |
| `accessLogFile` | `/dev/stdout` + `TEXT` | 访问日志进 stdout 才能被节点 filelog 采进 Loki；每行带 `outbound\|port\|subset\|host` 和 `response_flags`，是排路由/mTLS 的一手证据 |
| `enablePrometheusMerge` | `true` | 应用 `/metrics` 与 Envoy 指标在 15020 合并输出，注入后原有抓取不会失效 |
| `holdApplicationUntilProxyStarts` | `true` | 应用等 sidecar 就绪再启动，避免启动瞬间出网被拦 |
| 副本与资源 | pilot / gateway 各 1 副本，`autoscaleEnabled: false` | 单节点不折腾多副本；Requests 已经占了 CPU 66%，按最小可用给 |

sidecar 资源从默认 `100m/128Mi` 降到 `50m/96Mi`，limits `1C/512Mi`。

### 2.2 安装耗时与结果

```
=== 4. 安装（约 5 秒，镜像已在节点缓存） ===
  耗时: 5s
=== 5. 等待控制面就绪 ===
  deployment "istiod" successfully rolled out
  deployment "istio-ingressgateway" successfully rolled out
```

```
NAME                                    READY   STATUS    IMAGE
istiod-7499bcf5c8-7cwhw                 1/1     Running   docker.io/istio/pilot:1.31.5
istio-ingressgateway-c4bd4ffc8-2zpd6    1/1     Running   docker.io/istio/proxyv2:1.31.5
```

网关 Service：

```
NAME                   TYPE           EXTERNAL-IP       PORT(S)
istio-ingressgateway   LoadBalancer   192.168.200.200   15021:30959/TCP,80:31738/TCP,443:32092/TCP
```

### 2.3 镜像：没转存 Harbor，直接用 docker.io

`crictl pull docker.io/istio/pilot:1.31.5` 只用了 7.6 秒（80.6MB），`proxyv2` 6.5 秒（96.6MB），节点已有缓存。按惯例尝试转存 Harbor 到 `library` 项目，两次都失败：

- 直接 `ctr images push` → `content digest sha256:...: not found`（本地只有 amd64 层，manifest list 引用其他架构 blob）
- 加 `--platform linux/amd64` → 仍尝试推 index，Harbor 返回 `400 Bad Request / blob unknown to registry`

**结论：镜像小、拉取快，没必要转存，直接用 `docker.io/istio/*`**。Harbor 里因此残留两个不完整仓库（`library/istio/pilot`、`library/istio/proxyv2`，artifacts=1 但 manifest 404，DELETE API 返回 404 删不掉），属于已知残留。

如果哪天要求离线环境，正确做法是 `crane export` 或 `skopeo copy --all`，不要用 `ctr push`。

---

## 3. 注入 sidecar

### 3.1 关键约束：删 Pod，不要 rollout restart

`dev-app` 的 `maven-demo` Deployment 是 Helm 管的（release `maven-demo`，chart `maven-demo-1.0.0`），但同一命名空间里 ArgoCD 的 `demo-dev` Application 正盯着它做 selfHeal。

打注入标签本身不会被回滚（Application 的 `status.resources` 只有 1 个 Rollout + 2 个 Service，不含 Namespace，也没设 `managedNamespaceMetadata`）。但 **`kubectl rollout restart` 会往 Pod template 写 `kubectl.kubernetes.io/restartedAt`，这个改动会进 ArgoCD 的 diff 比对**。

所以重建统一用删 Pod：

```bash
kubectl -n dev-app delete pod -l app=maven-demo
```

ReplicaSet 自己拉起来的新 Pod 会带 sidecar，Deployment spec 一个字没动。

### 3.2 结果

```
NAME                          READY   STATUS
maven-demo-8494cd845b-hrslf   2/2     Running

containers: ['istio-proxy', 'maven-demo']
  istio-proxy    ready=True restarts=0  proxyv2:1.31.5
  maven-demo     ready=True restarts=0  maven-demo:1.0.64-1125220f4d83
```

证书已经签发：

```
RESOURCE NAME  TYPE        STATUS   VALID CERT  NOT AFTER              NOT BEFORE
default        Cert Chain  ACTIVE   true        2026-12-11T06:01:14Z   2026-12-10T05:59:14Z
ROOTCA         CA          ACTIVE   true        2036-12-07T05:59:55Z
```

配置同步（`istioctl proxy-status`）：

```
NAME                                  VERSION   SUBSCRIBED TYPES
istio-ingressgateway-...              1.31.5    3 (CDS,LDS,EDS)
maven-demo-8494cd845b-hrslf.dev-app   1.31.5    4 (CDS,LDS,EDS,RDS)
```

注入的额外开销（单 Pod）：

```
istio-proxy  requests: cpu 50m, memory 96Mi    limits: cpu 1, memory 512Mi
initContainer: istio-init（改 iptables 后退出）
```

### 3.3 访问日志确实生效了

```
[2026-12-10T06:01:40.631Z] "GET / HTTP/1.1" 200 - via_upstream - "-" 0 79 3 3 "-" "curl/8.12.1"
  "7d980a62-..." "10.244.150.55:8080" "10.244.150.55:8080" inbound|8080|| 127.0.0.6:44149 10.244.150.55:8080
  - default
```

应用本身功能无损，返回体没变：

```json
{"app":"maven-demo","version":"1.0.64-1125220f4d83","env":"dev","total":71.09}
```

**注意 `version` 字段**：`maven-demo` 的响应体自带镜像 tag，后面验证灰度分流全靠统计这个字段，不需要额外造探针接口。

### 3.4 为什么 demo-nginx 没注入

`dev-app` 里还有两个 `demo-nginx-*`（Argo Rollouts 的），打标签时它们已经在运行，且没有被重建，所以没有 sidecar。`istioctl analyze` 会报：

```
Warning [IST0103] (Pod dev-app/demo-nginx-...) The pod is missing the Istio proxy.
```

这是预期状态，不是故障。要注入就删 Pod 让它重建。

---

## 4. mTLS：PERMISSIVE 和 STRICT 差在哪

不配置任何 `PeerAuthentication` 时，默认是 **PERMISSIVE**：明文和 mTLS 都放行，只做"能加密就加密"，**不会拒绝明文**。

下发 STRICT（`manifests/istio/10-peerauthentication-strict.yaml`）后：

```
Effective PeerAuthentication:
   Workload mTLS mode: STRICT
Applied PeerAuthentication:
   default.dev-app
```

### 4.1 三方对照实测

| 来源 | 结果 | 说明 |
| --- | --- | --- |
| A. mesh 内（nettest，有 sidecar） | `{"app":"maven-demo","version":"1.0.64-..."}` | 通，走 mTLS |
| B. 节点直连 Pod IP:8080（明文） | `HTTP 000`，连接被拒 | 符合 STRICT 预期 |
| C. `test-app` 未注入的 Pod 跨命名空间访问 | `wget: error getting response: Connection reset by peer` | 符合 STRICT 预期 |

对照 B 在 PERMISSIVE 下是 `HTTP 200`，这就是"强制"和"建议"的区别。

### 4.2 STRICT 之后会连带失效的东西

- 节点上直接 `curl Pod IP`（排障习惯要改）
- Prometheus 按 Pod IP 抓应用 `/metrics`
- 未注入 sidecar 的命名空间（`test-app` / `prod-app`）跨命名空间调用
- 我们自己的 `istio-mesh` 抓取不受影响，因为 sidecar 的 15020 在 sidecar 内部，且有 `security.istio.io/tlsMode: istio` 标记

需要放行特定端口时，用 `portLevelMtls`：

```yaml
spec:
  mtls:
    mode: STRICT
  portLevelMtls:
    8080:
      mode: PERMISSIVE
```

---

## 5. 灰度：两版本怎么并存

### 5.1 标签设计（这里最容易出错）

`maven-demo` 的 Deployment selector 是 `app: maven-demo`（Helm 创建），selector **不可变**。

如果 v2 也打 `app: maven-demo`，v1 的 ReplicaSet 会把 v2 的 Pod 当成自己的副本，**缩容时直接把 v2 删掉**。所以：

| 对象 | labels |
| --- | --- |
| v1 Pod | `app: maven-demo` + `version: v1` + `canary-group: maven-demo` |
| v2 Pod | `app: maven-demo-v2` + `version: v2` + `canary-group: maven-demo` |

- v2 用独立 selector `app: maven-demo-v2`，v1 的 RS 认不到它
- 两版本共有 `canary-group: maven-demo`，给灰度入口 Service 选
- 原 `svc/maven-demo` 的 selector 是 `app: maven-demo`，**仍然只指向 v1，线上不受影响**

给 v1 补标签（只加 template label，selector 不动）：

```bash
kubectl -n dev-app patch deploy maven-demo --type=merge \
  -p '{"spec":{"template":{"metadata":{"labels":{"version":"v1","canary-group":"maven-demo"}}}}}'
```

### 5.2 权重实测

```bash
# DestinationRule 定义 v1/v2 subset，VirtualService 定权重
kubectl -n dev-app exec nettest -c nettest -- sh -c \
  'for i in $(seq 1 100); do wget -qO- -T 5 http://maven-demo-canary:8080/; echo; done' \
  | grep -o '"version":"[^"]*"' | sort | uniq -c
```

| 配置 | 实测结果 |
| --- | --- |
| v1 80 / v2 20 | 82 × 1.0.64，18 × 1.0.65 |
| v1 50 / v2 50 | 47 × 1.0.64，53 × 1.0.65 |
| v2 100 | 20 次全部 1.0.65 |

改权重是**热生效**，不需要重启任何 Pod，`istioctl proxy-config route` 里立刻能看到新的 weightedClusters。

访问日志里的 subset 直接可见：

```
"GET / HTTP/1.1" 200 - via_upstream ... outbound|8080|v2|maven-demo-canary.dev-app.svc.cluster.local
```

### 5.3 配额：单节点最现实的问题

`dev-app` 有 `ResourceQuota env-quota`：

```
Resource         Used    Hard
limits.cpu       1900m   4
pods             3       20
requests.cpu     200m    2
```

v1 的 sidecar 占 1C，v2 再加 1C，`kubectl set image` 时新 Pod 因为 `maxSurge` 起不来，卡在 `ImagePullBackOff` + `exceeded quota`。

两种解法，都用上了：

1. **v2 用 `Recreate` 策略**，避免 RollingUpdate 同时存在新旧 Pod
2. **用 Pod annotation 单独压 sidecar 资源**（比改全局配置精准）：

```yaml
annotations:
  sidecar.istio.io/proxyCPULimit: "300m"
  sidecar.istio.io/proxyMemoryLimit: "256Mi"
```

压完之后 `limits.cpu` 从 3400m 降到 3100m，v2 和测试客户端都起得来。

---

## 6. 故障注入、超时、重试的真实行为

三项里有两项的实际行为跟直觉不一样，都是踩过才确认的。

### 6.1 故障注入 abort（有效）

```yaml
http:
- fault:
    abort:
      percentage: {value: 100}
      httpStatus: 500
  route:
  - destination: {host: ..., subset: v2}
```

10 次请求全部失败，访问日志给出一手证据：

```
"GET / HTTP/1.1" 500 FI fault_filter_abort - "-" 0 18 0 - ... outbound|8080|v2|maven-demo-canary...
```

`FI` = Fault Injected，`fault_filter_abort` 直接说明是谁返回的 500。

### 6.2 超时：fault.delay 不受 route timeout 约束

配了 `fault.delay: 3s` + `timeout: 1s`，期望 1 秒就 504，实测**等满 3 秒后返回 200**：

```
耗时=3s exit=0 out={"app":"maven-demo","version":"1.0.64-..."}
```

原因：`fault.delay` 在 **router filter 之前**注入，`timeout` 是从 router 开始计时的上游超时。所以：

- 想验证 `timeout` 生效，必须有**真实的慢上游**（应用慢、网络慢），fault delay 测不出来
- 想模拟"超时"场景做演练，应该用 `perTryTimeout` + 慢后端，或者直接在客户端侧卡超时

### 6.3 重试：会回到同一个 subset，所以救不了"整桶坏"

对照组（50% 流量打到返回 500 的 v3）：**57% 成功**
实验组（同样 50/50，加 `attempts: 4` + `retryOn: 5xx`）：**54% 成功**

看起来"重试没生效"，实际是生效的，只是方向不对：

```
【无重试】v3 收到请求数 = 1
【开重试】v3 收到请求数 = 5   （1 主 + 4 重试）
```

重试确实发生了 4 次，但 **Envoy 重试会回到同一个 subset**，不会因为权重重新选桶。所以打向坏后端的请求重试 4 次仍然全落在坏后端，失败率不变。

换一个"抖动"后端（`split_clients` 让 20% 请求返回 500）再测：

| 条件 | 200 次请求 |
| --- | --- |
| 无重试 | 成功 162 / 失败 38（81%） |
| `attempts: 4` + `retryOn: 5xx` | 成功 200 / 失败 0（100%） |

**结论**：重试治的是瞬态抖动，治不了后端整体故障。对"整桶坏"的情况，应该靠 `outlierDetection`（异常实例摘除）+ 多副本，而不是加重试次数 —— 否则只是把坏后端的压力放大 5 倍。

---

## 7. 监控接入

### 7.1 指标在哪

| 端点 | 内容 | 条数（实测） |
| --- | --- | --- |
| `<pod>:15020/stats/prometheus` | 应用指标 + `istio_*`（merge 端口） | 131 条 `istio_*`，其中 `envoy_*` 也能看到 416 条 |
| `<pod>:15090/stats/prometheus` | 纯 Envoy stats | 416 条 |
| `istiod:15014/metrics` | `pilot_*` | 205 条 |

注入了 sidecar 的 Pod 会自动带三个 annotation（`enablePrometheusMerge` 的效果）：

```
prometheus.io/scrape = true
prometheus.io/port   = 15020
prometheus.io/path   = /stats/prometheus
```

### 7.2 两个 job

```yaml
- job_name: istio-mesh
  metrics_path: /stats/prometheus
  kubernetes_sd_configs: [{role: pod}]
  relabel_configs:
    - source_labels: [__meta_kubernetes_pod_annotation_prometheus_io_scrape]
      action: keep
      regex: "true"
    - source_labels: [__meta_kubernetes_pod_annotation_sidecar_istio_io_status]
      action: keep
      regex: ".+"
    # ... 端口拼接、namespace/pod/app 标签、cluster=corp-single-node

- job_name: istio-istiod
  static_configs: [{targets: ['istiod.istio-system.svc:15014']}]
```

### 7.3 三个坑

**坑 1：没有 Pod 发现权限。** 原有 12 个 job 全是 `static_configs`，ServiceAccount 没有 `pods` 的 list/watch，`kubernetes_sd` 直接失效。补 `manifests/istio/24-prometheus-rbac.yaml`（ClusterRole + Binding）。

**坑 2：只按 `prometheus.io/scrape=true` 过滤会把不相关 Pod 吸进来。** otel-collector（7472）和 istiod（15014）也带这个 annotation，被访问 `/stats/prometheus` 全部 404：

```
istio-mesh  http://10.244.150.95:7472/stats/prometheus   down  server returned HTTP status 404
istio-mesh  http://10.244.150.49:15014/stats/prometheus  down  server returned HTTP status 404
```

加一条 `sidecar.istio.io/status` 存在性过滤后，target 从 7 个降到 3 个（正好是 3 个注入的 Pod），全部 up。

**坑 3：YAML 缩进。** `prometheus.yml` 里 job 是 **2 空格**缩进（不是 4），追加时缩进错了会报：

```
yaml.parser.ParserError: while parsing a block mapping ... expected <block end>, but found '-'
```

改完 CM 要 `sleep 60` 等 kubelet 同步卷再 `POST /-/reload`，直接 reload 会用旧配置（target 数还是 26）。

### 7.4 最终状态

```
active 总数: 30  up: 28
  istio-istiod   1 个 (up 1)
  istio-mesh     3 个 (up 3)

count(istio_requests_total) = 11
count(pilot_xds) = 6
count(istio_agent_cert_expiry_seconds) = 4
```

历史上另外 2 个 down 的 `mysql-ha-agent`（命名空间已删）已从抓取配置一并移除，当前 39 个 target 全 up，与 Istio 无关。

### 7.5 看板里的三个指标语义坑

**坑 1：`istio_agent_cert_expiry_seconds` 本身就是剩余秒数**，不要再减 `time()`。写成 `min(...) - time()` 会得到 `-1796799072`（约 -57 年）。

```
pod=maven-demo-595fdd7b4b-k8z6d  值=84942.1   ← 23.6 小时，正确
```

**坑 2：mTLS 占比必须用 `reporter="destination"` 统计。** 用全量算出来只有 50.9%，因为 `reporter=source` 侧对上游一律报 `unknown`：

```
{'connection_security_policy': 'mutual_tls', 'reporter': 'destination'}  2.22 req/s
{'connection_security_policy': 'unknown',    'reporter': 'source'}       2.19 req/s
```

只用 destination 视角，结果才是 **100%**。

**坑 3：`istio_tcp_connections_opened_total` 对 HTTP 服务没有数据。** 它只统计 TCP 协议代理。HTTP 服务要换成 `rate(istio_requests_total)` 或 `envoy_cluster_upstream_cx_*`。

### 7.6 看板内容

`manifests/monitoring/dashboards/istio-mesh.json`，uid `istio-mesh-overview`，10 个面板：

| 面板 | 指标 |
| --- | --- |
| 网格内请求成功率 | `istio_requests_total{reporter="destination"}` 去掉 5xx |
| mTLS 加密流量占比 | `connection_security_policy="mutual_tls"` 占比 |
| P95 响应延迟 | `istio_request_duration_milliseconds_bucket` |
| 工作负载证书最短剩余 | `min(istio_agent_cert_expiry_seconds)` |
| 请求速率 | 按 `destination_workload` |
| 延迟分位 | P50 / P95 / P99 |
| 响应码分布 | 按 `response_code` 堆叠 |
| istiod xDS 推送速率 | `pilot_xds_pushes` |
| 代理配置收敛 P95 | `pilot_proxy_convergence_time_bucket` |
| 5xx 错误率 | 按 `destination_workload` |

看板 CM 必须用 `kubectl replace`，不要 `apply`（会撞 256KB annotation 上限）：

```bash
kubectl -n monitoring create cm grafana-dashboards --from-file=<目录>/ --dry-run=client -o yaml \
  | kubectl replace -f -
kubectl -n monitoring rollout restart deploy/grafana   # 热加载不稳定时手动重启
```

---

## 8. 报错对照

| 报错 / 现象 | 原因 | 处置 |
| --- | --- | --- |
| `IST0142 ... lower than the minimum version: 1.33` | Istio 版本高于 K8s 支持 | 降到 1.31.x，别硬装 |
| `istioctl uninstall -y` 报缺 `--revision/--filename/--purge` | 1.31 起卸载要求显式指定范围 | 直接 `install -y -f` 覆盖即可 |
| `exceeded quota: env-quota, requested: limits.cpu=1100m` | sidecar 默认 1C，配额不够 | Pod annotation `proxyCPULimit`，或 Deployment 改 Recreate |
| `Back-off pulling image ... 1.0.65-xxx: not found` | 镜像 tag 猜错 | 用 `kubectl get deploy -o jsonpath='{...image}'` 取现网真实 tag |
| `Failed to pull ... rpc error: code = NotFound` | 同上，或 Harbor 项目权限 | 同上 |
| 新 Pod 一直 `1/2`，sidecar Ready 但应用没起 | 镜像拉不到，或探针失败 | `kubectl describe pod` 看 Events |
| `pods "nettest" is forbidden: failed quota` | 客户端 Pod 没写 resources | 补 requests/limits |
| `istio-mesh ... 404 Not Found` | 抓到了 otel-collector / istiod 的端口 | relabel 加 `sidecar.istio.io/status` 过滤 |
| `unable to list pods` | 缺 RBAC | 补 `prometheus-pod-discovery` |
| `yaml.parser.ParserError ... found '-'` | 追加 job 时缩进错（应为 2 空格） | 对齐现有 job |
| target 数没变、指标还是旧配置 | reload 早于卷同步 | `sleep 60` 后再 reload |
| 看板证书面板显示 -17 亿 | 多减了 `time()` | 直接用 `min(istio_agent_cert_expiry_seconds)` |
| mTLS 占比只有 50% | 混入了 `reporter=source` | 加 `reporter="destination"` |
| `istioctl proxy-config secret` 无输出 | Pod 名/命名空间错，或没注入 | 先 `kubectl get pod -o jsonpath` 确认 |
| 访问日志为空 | `cm istio` 的 `mesh.accessLogFile` 没生效 | `kubectl -n istio-system get cm istio -o yaml` 核对 |
| sidecar 里 `curl: not found` | proxyv2 是 distroless | 另起注入过的 Pod 当客户端 |

---

## 9. 日常操作速查

```bash
# 看网格全局
istioctl proxy-status
istioctl analyze -n dev-app

# 看某个 Pod 的路由/证书/集群
istioctl proxy-config route   <pod> -n dev-app
istioctl proxy-config secret  <pod> -n dev-app
istioctl x describe pod       <pod> -n dev-app

# 看 mesh 全局配置（accessLogFile 等）
kubectl -n istio-system get cm istio -o yaml

# 查 mTLS 实际状态
istioctl x describe pod <pod> -n dev-app | grep -A2 'Effective PeerAuthentication'

# 改完 IstioOperator 幂等覆盖
istioctl install -y -f /tmp/istio-values.yaml

# 卸载（保留 CRD，避免连带删掉所有 Istio 资源）
istioctl uninstall --purge -y
```

---

## 10. 现状与边界

**已经在跑的**：istiod + ingressgateway（VIP 192.168.200.200）、`dev-app` 全量注入 + STRICT mTLS、v1/v2 灰度入口（当前 100% v1）、Prometheus 抓取 + Grafana 看板。

**刻意没做的**：

- `prod-app` 保持不注入。生产要接入必须单独评估：配额、探针、Prometheus 抓取路径、STRICT 之后外部调用方全要改。
- `test-app` 未注入，可以随时接（流程同 `dev-app`，删 Pod 即可）。
- 没有 egressGateway。出口统一走宿主机网关，装了反而多一跳。
- Harbor 里两个半成品 `library/istio/*` 残留未清（DELETE 返回 404），不影响运行。

**往生产演进要补的**：

1. 控制面多副本（`replicaCount: 2` + PDB），单节点当前无意义，但多节点后必须
2. `outlierDetection` 异常实例摘除 —— 比重试更该优先配
3. 网关接真实域名 + TLS（当前 VIP 只到 80/443，未配 `Gateway` 资源）
4. 用 `AuthorizationPolicy` 做服务间访问控制（当前只有 mTLS 认证，没有授权）
5. 把 `IstioOperator` 纳入 GitOps，而不是留在 `/tmp` 手工维护