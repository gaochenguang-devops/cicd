---
title: Kiali：Istio 的 Web 控制台
service: istio
type: runbook
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-13
---

# Kiali：Istio 的 Web 控制台

> 一句话：Istio 本身**没有** Web 界面，Kiali 是官方配套 UI —— 打开浏览器就能看服务拓扑、流量走向、错误率、配置是否写错，还能点进某个 Pod 看 Envoy 的 xDS 配置和日志。
>
> 本文所有数字都是 **2026-12-13 本集群实测**（Kiali v2.36.0 / Istio 1.31.5 / K8s 1.32.13），不是设计目标。
>
> 访问地址：**`https://kiali.corp.local`**，用户名 `monitoring`，密码 `${GATEWAY_BASIC_PASS}`（网关 Basic Auth，与 Prometheus / Kibana 共用一份 `htpasswd`）。

![Kiali 概述页](../images/kiali/kiali-overview.png)

---

## 0. 先回答三个最常见的问题

| 问题 | 答案 |
| --- | --- |
| Istio 自带 UI 吗？ | **不带**。只有 `istiod`（控制面）+ Envoy（数据面），配置靠 YAML / `istioctl` / `kubectl`，官方不提供任何页面。 |
| 那装什么？ | **Kiali**（官方推荐，Apache-2.0）。另外两个可选：Grafana 的 Istio 看板（只有指标）、Jaeger（只有链路）。Kiali 的价值是**把这三个串起来**：拓扑图点服务 → 跳到它的指标看板 → 跳到它的 trace。 |
| 装之前必须满足什么？ | ① 镜像能拉到（本文用 Harbor 转存，集群出不了外网）；② 有 Prometheus（指标）、可选 Grafana + Jaeger；③ 有一个入口（本文走 `gateway` + `kiali.corp.local`）。 |

---

## 1. 现场值（改配置时照这张表抄）

| 项 | 值 |
| --- | --- |
| Helm release / chart | `kiali-server` / `kiali-server-2.36.0`（`https://kiali.org/helm-charts`） |
| 命名空间 | `istio-system` |
| 镜像 | `harbor.corp.local/apps/kiali:v2.36.0`（源 `quay.io/kiali/kiali:v2.36.0`） |
| 副本 / 资源 | 1 副本，requests `50m/128Mi`、limits `300m/512Mi`（实测空载 ~15m/90Mi） |
| Service | `kiali.istio-system:20001`，ClusterIP **10.100.193.35**（网关里必须写这个字面量） |
| 入口 | `https://kiali.corp.local` → 网关 VIP `192.168.200.210` → Basic Auth → Kiali |
| 认证方式 | Kiali 侧 `auth.strategy=anonymous`（自己不登录），**鉴权在网关** |
| 数据源 | Prometheus `http://prometheus.monitoring.svc.cluster.local:9090`（v2.55.1）、Grafana `https://grafana.corp.local`、Jaeger `http://jaeger.tracing.svc.cluster.local:16686`（v2.23.0） |
| 参数文件 | 仓库 `manifests/istio/kiali-values.yaml` |

---

## 2. 安装（五步，全部可直接复制）

### 2.1 第一步：把镜像转存到 Harbor

集群节点出不了外网（`quay.io` 直接 401），必须先落地到 Harbor。脚本：`scripts/istio/01-mirror-kiali-image.sh`。

```bash
# 在 192.168.200.12 上执行（podman 已在用，与本平台其它镜像同一套姿势）
podman login harbor.corp.local -u 'robot$apps+ci-builder' -p '<HARBOR_ROBOT_PASS>' --tls-verify=false
podman pull quay.io/kiali/kiali:v2.36.0
podman tag  quay.io/kiali/kiali:v2.36.0 harbor.corp.local/apps/kiali:v2.36.0
podman push harbor.corp.local/apps/kiali:v2.36.0 --tls-verify=false
```

预期最后一行是 `Writing manifest to image destination`。

> **为什么不用 skopeo / ctr？** 这台机器没装 skopeo；`ctr` 也能推，但少了 `--creds` 的顺手机制，还要手工处理 `--plain-http`，podman 一条命令最省事。

### 2.2 第二步：给 `istio-system` 建拉取密钥

`istio-system` 里原本没有 `harbor-regcred`（只有 `istio-ca-secret`），直接装会 `ImagePullBackOff`。从已有命名空间复制一份即可（同一套 robot 账号）：

```bash
kubectl -n test-app get secret harbor-regcred -o yaml \
  | sed 's/namespace: test-app/namespace: istio-system/' \
  | kubectl apply -f -
# 预期：secret/harbor-regcred created
```

### 2.3 第三步：准备 `values.yaml`

完整文件在 `manifests/istio/kiali-values.yaml`，关键段落解释如下（**每一项为什么这么写**）：

```yaml
auth:
  strategy: anonymous        # ← 见 §7，认证交给网关，Kiali 自己不弹登录框

deployment:
  image_name: harbor.corp.local/apps/kiali
  image_version: v2.36.0
  image_pull_policy: IfNotPresent
  image_pull_secrets: [harbor-regcred]   # ← 不写会 ImagePullBackOff
  ingress:
    enabled: false           # ← 统一走 gateway，不用 chart 自带 Ingress
  resources:
    requests: {cpu: 50m, memory: 128Mi}
    limits:   {cpu: 300m, memory: 512Mi}

server:
  port: 20001                # ← 网关 backend 端口就取它
  web_root: /
  metrics_enabled: true      # ← /metrics 给 Prometheus 抓 Kiali 自己

external_services:
  prometheus:
    url: http://prometheus.monitoring.svc.cluster.local:9090   # ← 必须集群内 Service 名
  grafana:
    enabled: true
    internal_url: http://grafana.monitoring.svc.cluster.local:3000
    external_url: https://grafana.corp.local                   # ← 浏览器点"看 Grafana"跳这个
  tracing:
    enabled: true
    internal_url: http://jaeger.tracing.svc.cluster.local:16686
    external_url: https://jaeger.corp.local
    use_grpc: false
```

三个**容易踩的坑**，先记住：

1. **`internal_url` / `external_url`**：2.36 起 `in_cluster_url` / `url` 已废弃，日志里会出现 `DEPRECATION NOTICE`，不影响运行但会刷屏。
2. **绝对不要写 `kiali_feature_flags.clustering.enabled: false`**。v2 前端启动时要读 `status.clusters`，关掉之后页面**永远停在 `Loading...`**（本文实测踩过，改回来立刻正常）。
3. **不要在浏览器地址里带账号密码**（如 `https://<user>:<pass>@kiali.corp.local`）。浏览器会把 `location` 变成带凭据的 URL，Kiali 前端所有 `fetch()` 直接抛 `Request cannot be constructed from a URL that includes credentials`，表现同样是**卡在 `Loading...`**。正常做法是让它弹一次 Basic Auth 对话框，或让浏览器记住密码。

### 2.4 第四步：helm 安装

```bash
helm repo add kiali https://kiali.org/helm-charts   # 已加过会提示 exists
helm repo update kiali
helm upgrade --install kiali-server kiali/kiali-server \
  -n istio-system -f kiali-values.yaml --wait --timeout 5m
```

预期输出：`STATUS: deployed`、`The Kiali Server [v2.36.0] has been installed in namespace [istio-system]`。

### 2.5 第五步：验证 Pod 与日志

```bash
kubectl -n istio-system get pod -l app.kubernetes.io/name=kiali
# NAME                    READY   STATUS    RESTARTS   AGE
# kiali-6465ff944c-dvgt7  2/2     Running   0          40s        ← 2/2 是 nginx 之外的 istio-proxy

kubectl -n istio-system logs deploy/kiali --tail=30 | grep -E "authentication strategy|Prometheus connected|Kiali: Version"
# Using authentication strategy [anonymous]
# Prometheus connected -- metrics features restored
# Kiali: Version: v2.36.0, Commit: 6e047f7, Go: 1.26.10
```

只要看到 **`Prometheus connected`**，拓扑图/健康度就有数据了；看不到就是 Prometheus 地址写错或被 NetworkPolicy 拦。

---

## 3. 接进统一入口（`kiali.corp.local`）

本平台所有组件都走 `gateway`（nginx，VIP `192.168.200.210`），不要让用户记 IP:端口。四步：

**① 取 ClusterIP**（网关里只能用字面量，不能用 Service 域名 —— 用域名 nginx 启动直接 `[emerg] host not found in upstream`）：

```bash
kubectl -n istio-system get svc kiali -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}'
# 10.100.193.35:20001
```

**② 在 `gateway/nginx.conf` 加 server 段**（已加好，此处是要点）：

```nginx
server {
    listen 443 ssl;
    server_name kiali.corp.local;
    ssl_certificate     /etc/nginx/tls/tls.crt;     # *.corp.local 通配符，不用另签
    ssl_certificate_key /etc/nginx/tls/tls.key;
    client_max_body_size 64m;
    auth_basic           "corp kiali";              # ← Kiali 自己 anonymous，鉴权在这里
    auth_basic_user_file /etc/nginx/auth/htpasswd;
    set $backend 10.100.193.35:20001;
    location = /healthz { access_log off; auth_basic off; return 200 "ok\n"; }
    location / { proxy_pass http://$backend; proxy_set_header Host $host; }
}
```

**③ 发布 + 自动回归**（改配置不重启 Pod，reloader 热重载，失败自动回滚）：

```powershell
cd scripts\gateway
.\440-deploy-gateway.ps1 -DryRun     # 先 nginx -t
.\440-deploy-gateway.ps1             # 正式发布，按 expected-status.tsv 回归 19 个域名
```

预期：`kiali 401 ✓`、`全部通过`、`当前累计重启次数：0`。

**④ 域名解析两处都要加**：

```bash
# 集群内（CoreDNS 权威区，供 Pod 访问）
kubectl -n kube-system get cm coredns-corp-hosts -o jsonpath='{.data.corp\.hosts}'
# 形如 "192.168.200.210 gitlab.corp.local ... kiali.corp.local"，缺就补（脚本 scripts/istio/03-coredns-normalize.sh）
```

```powershell
# 你的 Windows（C:\Windows\System32\drivers\etc\hosts，需管理员）
Add-Content C:\Windows\System32\drivers\etc\hosts "192.168.200.210 kiali.corp.local"
```

验证：

```bash
curl -sk -o /dev/null -w "%{http_code}\n" --resolve kiali.corp.local:443:192.168.200.210 https://kiali.corp.local/          # 401（没带认证，正常）
curl -sk -u monitoring:${GATEWAY_BASIC_PASS} -o /dev/null -w "%{http_code}\n" --resolve kiali.corp.local:443:192.168.200.210 https://kiali.corp.local/console/overview   # 200
```

---

## 4. 页面怎么用（对着截图看）

### 4.1 概述（Overview）

![概述](../images/kiali/kiali-overview.png)

四个数字卡片，一眼判断网格是否健康：

- **集群 (1)**：接进来的 K8s 集群数；
- **控制平面 (1)**：`istiod` 是否健康（这里 1 绿勾）；
- **数据平面 (44)**：44 个带 sidecar 的命名空间，其中 29 正常 + 15 未知（未知 = 命名空间里没有流量，不代表故障）；`Sidecar 44` 是实际注入的 Pod 数；
- **配置 (8)**：8 条 Istio 配置对象，**7 绿 + 1 黄警告** —— 黄色就是 `istioctl analyze` 会报的问题，点进去能看到具体是哪条 VirtualService / DestinationRule 写错了。

下半部分是"服务洞察"：按错误率、延迟排 TOP，`maven-demo` 延迟 47.51ms、错误率 0.00%（本文实测）。

### 4.2 图（Graph）—— Kiali 最值钱的功能

![拓扑图](../images/kiali/kiali-graph.png)

操作路径：左侧「图」→ 选命名空间（`test-app`）→ 选 `Versioned app graph` → 时间窗 `最近 10m`。

这张图里发生了什么（实测数据）：

- 节点 `kiali-traffic`（压测 Job）→ `maven-demo`（1 个 Service、2 个版本、2 条边）；
- 右侧面板：入站 **0.73 RPS**、成功率 **100.00%**、错误率 **0.00%**。

**怎么读图**：

| 元素 | 含义 |
| --- | --- |
| 方框 = 工作负载，圆角框 = 版本，三角 = Service | 箭头方向就是请求方向 |
| 边框红 / 黄 | 红 = 错误率高（默认 >10% 或 5xx），黄 = 降级（成功率 < 100%） |
| 数字徽标（如图中 `1`） | 该节点的流量百分比 / 健康徽标，鼠标悬停看明细 |
| 右侧「入站/出站/总计」 | 当前选中节点的 RPS、成功率、错误率、响应时间分布 |
| 底部按钮 | `Reset View` 复位、`Hide Healthy Edges` 只看异常边、布局切换（Dagre / Grid / Concentric） |

**没有流量就没图**：Kiali 的图全部来自 Prometheus 的 `istio_requests_total` 等指标，空载命名空间会是空白页 —— 这不是故障。造流量的最小办法（注意 `test-app` 有 ResourceQuota，**必须写 resources**，否则 Job 起不来，报 `must specify limits.cpu`）：

```bash
kubectl -n test-app create job kiali-traffic --image=harbor.corp.local/library/busybox:1.36 -- \
  sh -c 'for i in $(seq 1 120); do wget -q -O /dev/null http://maven-demo:8080/actuator/health; sleep 1; done'
# 别用 kubectl create job --image 起不带 resources 的 Pod，配额会直接拒；带 resources 的写法见 scripts/istio/09-traffic-busybox.sh
```

### 4.3 其他页面

| 菜单 | 用途 | 典型动作 |
| --- | --- | --- |
| **网格 / Mesh** | 控制面、数据面、配置三类对象的健康总览 | 升级 Istio 后确认 `istiod` 与所有 sidecar 版本一致 |
| **命名空间** | 每个 ns 的健康徽标、是否注入 sidecar | 判断哪个业务方还没开注入 |
| **应用 / 服务 / 工作负载** | 列表 + 单对象详情（指标、日志、trace、Envoy 配置） | 排查某个 Pod 的 5xx：详情页 → `Envoy` 标签页看 cluster/route |
| **Istio 配置** | 所有 Gateway / VirtualService / DestinationRule / PeerAuthentication | 黄色感叹号 = 配置有问题，点开看校验原因 |
| **分布式跟踪** | 直接跳到 `https://jaeger.corp.local` | 从拓扑图点节点 → 跳该服务的 trace 列表 |

**三个高频下钻动作**（都是点鼠标，不用敲命令）：

1. 拓扑图点 `maven-demo` → 右侧「日志」→ 直接看该 Pod 最近日志（用的是 K8s API，不需要装 Loki）；
2. 工作负载详情 → 「Envoy」→ 看 `clusters` / `listeners` / `routes`，等价于 `istioctl proxy-config`，但不用记参数；
3. 服务详情 → 「跟踪」→ 带 `service=maven-demo` 跳 Jaeger，省掉手拼查询。

---

## 5. 验证清单（装完照着打勾）

| # | 检查 | 命令 / 位置 | 期望 |
| --- | --- | --- | --- |
| 1 | Pod 就绪 | `kubectl -n istio-system get pod -l app.kubernetes.io/name=kiali` | `2/2 Running` |
| 2 | 数据源 | `kubectl -n istio-system logs deploy/kiali \| grep "Prometheus connected"` | 有该行 |
| 3 | 状态接口 | `curl -sk -u monitoring:${GATEWAY_BASIC_PASS} --resolve kiali.corp.local:443:192.168.200.210 https://kiali.corp.local/api/status` | 200，`externalServices` 里 K8s 1.32.13 / Prometheus 2.55.1 / Jaeger 2.23.0 |
| 4 | 网格对象 | 同上 `/api/istio/status` | `istiod` / `istio-ingressgateway` 均 `Healthy` |
| 5 | 拓扑数据 | 页面「图」选有流量的 ns | 有节点和边（空载为空白，属正常） |
| 6 | 域名回归 | `.\440-deploy-gateway.ps1` | `kiali 401 ✓` |

本机实测记录（2026-12-13）：

```
/api/status          → 200，Kiali v2.36.0，K8s 1.32.13，Prometheus 2.55.1，Jaeger 2.23.0
/api/namespaces      → 200，47 个命名空间
/api/namespaces/graph?namespaces=test-app → 节点 2 / 边 1，HTTP 0.73 RPS，成功率 100%
```

---

## 6. 常见故障对照

| 现象 | 根因 | 处理 |
| --- | --- | --- |
| 一直 `Loading...`（控制台只加载 logo） | ① 地址栏带了 `user:pass@`；② `clustering.enabled=false` | 去掉 URL 里的凭据，让它弹认证框；删掉那个 feature flag 后 `helm upgrade` |
| Pod `ImagePullBackOff` | `istio-system` 没有 `harbor-regcred` | 执行 §2.2 |
| 页面 401 循环弹窗 | 网关 `htpasswd` 密码不对（`monitoring` 用户） | 用 `.env` 的 `GATEWAY_BASIC_PASS`；改密码要重建 `gateway-basic-auth` Secret |
| 502 / 421 | 网关 backend 写的 Service 域名或 IP 过期了（Pod 重建后 ClusterIP 一般不变，但 Service 删了重建会变） | 重新取 ClusterIP 改 `gateway/nginx.conf`，走 `440-deploy-gateway.ps1` |
| 拓扑图空白 | 没有流量 / Prometheus 没采到 `istio_requests_total` | 造流量（§4.2）；查 Prometheus `count(istio_requests_total)` |
| 「配置」卡片黄色 | 有 Istio 对象校验不通过 | 点进去看具体对象，或 `istioctl analyze -A` |
| Grafana / Jaeger 按钮跳错地址 | `external_url` 没配 | 改成 `https://grafana.corp.local` / `https://jaeger.corp.local` |
| `TargetDown` 反复告警，对象是 `istio-system` 里某个 `IP:15020` | 见 §6.1：kiali chart 自带的 NetworkPolicy 只放通 20001/9090，把 sidecar 的 15020 挡了 | `kubectl apply -f manifests/istio/kiali-mesh-metrics-policy.yaml` |

### 6.1 TargetDown 反复告警：`10.244.x.x:15020`（2026-12-13 实录）

现象：告警说抓不到 `istio-system` 里 `10.244.150.123:15020`，但对照 Pod 是 `kiali-8578b5d4f7-vrwnm`，2/2 Running、`healthz/ready=200`、宿主机 `curl` 该端口 13ms 返回 729KB 正常。

**排查顺序（别按告警文案只看 Pod 和 Endpoints，这里两者都正常）**

```bash
# 1) Prometheus 侧到底报什么错
kubectl -n monitoring port-forward svc/prometheus 19090:9090 &
curl -s "http://127.0.0.1:19090/api/v1/targets?state=active" | \
  python3 -c 'import json,sys;[print(t["scrapeUrl"],t["health"],t.get("lastError")) for t in json.load(sys.stdin)["data"]["activeTargets"] if "15020" in t["scrapeUrl"] and t["health"]=="down"]'
# 输出：Get "http://10.244.150.123:15020/stats/prometheus": context deadline exceeded   dur=10.0003s

# 2) 从 Prometheus Pod 里复测，对比另一个正常 target
kubectl -n monitoring exec deploy/prometheus -c prometheus -- wget -T 12 -O /dev/null http://10.244.150.123:15020/stats/prometheus
# kiali 的：download timed out；api-gateway 的：340k 0:00:00 正常
```

区别在这里：**宿主机到 Pod 不通策略、Prometheus Pod 到 Pod 走 NetworkPolicy**。查一眼就明白：

```bash
kubectl -n istio-system get networkpolicy kiali -o yaml
# spec.ingress[0].ports 只有 20001、9090 —— 没有 15020/15090
# policyTypes: [Ingress] + podSelector 命中 kiali Pod，等于「除这两端口外全部拒绝」
```

**根因**：`kiali-server` chart 2.36.0 默认 `network_policy.enabled=true`，但它不知道 sidecar 注入后还有 Envoy 的 `15020`（`/stats/prometheus`）和 `15090`。包被策略丢弃（不是拒绝，所以表现为超时而不是 connection refused），Prometheus 10s 超时 → `up=0` → `TargetDown` 每 2 分钟复发。

**修复**：新增一条并集策略（NetworkPolicy 是 allow 并集，不会覆盖 Helm 那条，`helm upgrade` 也不会删它）：

```bash
kubectl apply -f manifests/istio/kiali-mesh-metrics-policy.yaml
```

放通 `monitoring`、`istio-system` 两个命名空间到 15020/15090/15021。实测 40s 后：

```
job=istio-mesh  health=up  err=  dur=0.015s
up{job="istio-mesh",namespace="istio-system",pod="kiali-8578b5d4f7-vrwnm"} = 1
ALERTS{alertname="TargetDown"} 条数 0；Alertmanager 中同告警 0 条
```

**同类风险**：任何「Helm chart 自带 NetworkPolicy + 又注入了 sidecar」的组件都会踩这个坑（策略只写业务端口）。判断方法：`kubectl get networkpolicy -A`，凡是 `policyTypes` 含 Ingress 且端口列表里没有 15020 的，都补一条允许抓取的策略。

> 当天晚些时候 argocd 又复发了一次同类告警（`10.244.150.40:15020`，`argocd-repo-server` 被驱逐重建后首次注入 sidecar，撞上 chart 自带的 8081/8084 策略）。完整排查方法、两类根因、全量审计脚本见 `docs/04-可观测与告警/TargetDown排查手册.md`；argocd 侧修复清单：`manifests/istio/argocd-mesh-metrics-policy.yaml`。

---

## 7. 认证方式怎么选（三选一）

当前用的是**方案 A**，够用且和平台风格一致。

### A. 网关 Basic Auth + Kiali anonymous（当前）

- 好处：不用发 token、不用建 OIDC client，浏览器记住密码即可；
- 代价：所有人看到的都是同一个身份（页头显示 `anonymous`），Kiali 里的"写"操作（改 VirtualService）也是同一个权限；
- 加固：想彻底只读，在 values 里加 `deployment.view_only_mode: true` 再 `helm upgrade`。

### B. Kiali 自己发 token（`auth.strategy: token`）

适合"不想在网关加认证、但要求每人一个身份"的场景。**注意：这个模式下 API 只认 cookie，`Authorization: Bearer` 直接 `curl` 会 401**（实测），正确姿势是浏览器登录页粘贴 token：

```bash
kubectl -n istio-system create token kiali --duration=24h   # ServiceAccount 名就叫 kiali
```

然后把 token 粘到 Kiali 登录页。缺点：24h 过期，天天换。

### C. 接 Keycloak OIDC（与本平台其它组件一致，未实测）

`keycloak` 已在线（`https://keycloak.corp.local`，realm `corp`）。做法：在 `corp` realm 建 client（`Client ID: kiali`，`Valid Redirect URIs: https://kiali.corp.local/*`），然后：

```yaml
auth:
  strategy: openid     # 2.36 用 openid，不是旧的 oidc
  openid:
    issuer_uri: https://keycloak.corp.local/realms/corp
    client_id: kiali
    client_secret: <从 Keycloak 复制>
    scopes: [openid, profile, email, groups]
    username_claim: preferred_username
```

切之前先确认浏览器能访问 `issuer_uri`（Kiali 在服务端也会去拉 `.well-known`，所以集群内也要能解析并信任内部 CA；必要时挂 `additional_ca_bundle`）。**这条路径没有在本集群跑通验证，属于可选升级项。**

---

## 8. 日常运维

```bash
# 看版本与参数
helm -n istio-system list
helm -n istio-system get values kiali-server | head -30

# 改配置（改 manifests/istio/kiali-values.yaml 后）
helm upgrade kiali-server kiali/kiali-server -n istio-system -f kiali-values.yaml --wait

# 升级 Kiali 版本三步：Harbor 转存新 tag → 改 values 的 image_version → helm upgrade
helm repo update kiali && helm search repo kiali/kiali-server --versions | head -5

# 回滚
helm -n istio-system rollback kiali-server            # 回上一版
helm -n istio-system history kiali-server             # 看所有 revision（当前 4）

# 卸载（会删 ClusterRole，但不影响 Istio 本体）
helm -n istio-system uninstall kiali-server
kubectl -n istio-system delete secret harbor-regcred   # 可选
```

**版本兼容**：Kiali 2.36 对应 Istio 1.24~1.31 区间。本集群 Istio 1.31.5，页面无版本告警；如果哪天升 Istio 到 1.32+，先查 [Kiali 官方兼容表](https://kiali.io/docs/installation/installation-guide/prerequisites/) 再升 Kiali。

**资源与位置**：Kiali 只读 K8s API + 查 Prometheus，本身无状态、无 PVC，删了随时能重建 —— 别把它当有状态组件备份。

---

## 9. 本轮落地清单

| 类型 | 文件 |
| --- | --- |
| Helm 参数 | `manifests/istio/kiali-values.yaml` |
| 脚本 | `scripts/istio/01-mirror-kiali-image.sh`（镜像转存）、`02-coredns-add-kiali.sh` / `03-coredns-normalize.sh`（域名表）、`04-verify-kiali-api.sh`（API 验收）、`09-traffic-busybox.sh`（造流量） |
| 网关 | `gateway/nginx.conf` 新增 `kiali.corp.local` 段；`gateway/expected-status.tsv` 新增 `kiali 401` 基线（19 个站点） |
| 截图 | `docs/08-服务网格/images/kiali/kiali-overview.png`、`kiali-graph.png` |
| 关联文档 | `docs/01-入口与网络/访问层与证书.md`（§4 域名表已加 kiali）、`docs/08-服务网格/Istio服务网格.md` |