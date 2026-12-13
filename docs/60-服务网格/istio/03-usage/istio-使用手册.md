---
title: Istio 使用手册
service: istio
type: usage
env: [dev, test, prod]
version: 1.31.5
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/istio/
---

# Istio 使用手册

> 三条主线：**看拓扑**、**做一次灰度**、**修 sidecar 相关故障**。

## 1. 开始之前

```bash
kubectl -n istio-system get pod
# 期望：istiod-xxx、istio-ingressgateway-xxx、istio-egressgateway-xxx、kiali-xxx 全 Running

kubectl -n istio-system get svc istiod                       # 15012(webhook) / 15014(debug)
kubectl get ns -L istio-injection | grep enabled              # 哪些 ns 开了注入
curl -sk -o /dev/null -w '%{http_code}\n' https://kiali.corp.local/kiali/   # 200
```

**判据**：控制面全 Running，Kiali 200。

**最重要的一条**：

```bash
kubectl get pod -A -o json | jq -r '.items[] | select([.spec.containers[].name]|index("istio-proxy")) | "\(.metadata.namespace)/\(.metadata.name)  \(.status.containerStatuses[]|select(.name=="istio-proxy")|.ready)"'
```

**看到什么**：每个带 sidecar 的 Pod 一行，末尾 `true`/`false`。**`false` 就是网格故障的源头。**

## 2. 第一次上手：看服务拓扑并做一次灰度（10 分钟）

### 第 1 步：Kiali 里看拓扑

`https://kiali.corp.local` → 选 namespace（如 `prod-app`）→ `Graph`。

| 页面元素 | 含义 |
|---|---|
| 方形节点 | 工作负载 |
| 连线 | 调用关系 |
| 线颜色 | 绿=正常、黄=有 4xx、红=有 5xx |
| 线粗细 | 流量大小 |
| 节点边框 | 有 mTLS 锁图标 = 加密 |

**判据**：能看到 `gateway → maven-demo` 的连线，且是绿色。

**Kiali 的价值**：它是唯一能一眼看出「谁在调谁、哪条线红了」的地方。指标看板要一个个服务看，Kiali 是全局。

### 第 2 步：确认目标服务注入了 sidecar

```bash
kubectl -n prod-app get pod -l app=maven-demo \
  -o jsonpath='{.items[0].spec.containers[*].name}'; echo
```

**判据**：输出里有 `istio-proxy`。没有就是没注入（看 namespace label）。

### 第 3 步：打标签区分版本

```bash
kubectl -n prod-app label deploy maven-demo version=v1 --overwrite
kubectl -n prod-app get pod -l app=maven-demo --show-labels
```

**判据**：Pod 的 label 里有 `version=v1`。

### 第 4 步：写 DestinationRule 定义 subset

```yaml
apiVersion: networking.istio.io/v1
kind: DestinationRule
metadata:
  name: maven-demo
  namespace: prod-app
spec:
  host: maven-demo
  subsets:
  - name: v1
    labels: {version: v1}
  - name: v2
    labels: {version: v2}
```

```bash
kubectl apply -f dr.yaml
kubectl -n prod-app get destinationrule maven-demo -o wide
```

### 第 5 步：写 VirtualService 分 20% 给 v2

```yaml
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: maven-demo
  namespace: prod-app
spec:
  hosts: [maven-demo]
  http:
  - route:
    - destination: {host: maven-demo, subset: v1}
      weight: 80
    - destination: {host: maven-demo, subset: v2}
      weight: 20
```

```bash
kubectl apply -f vs.yaml
```

**验证分流真的生效**：

```bash
for i in $(seq 20); do
  curl -s http://maven-demo.prod-app.svc:8080/version
done | sort | uniq -c
```

**判据**：约 16 次 v1、4 次 v2。**不生效的三个原因**：Pod 没 `version` label、`host` 写成了 FQDN 而 VS 里是短名、VS 的 namespace 与服务不同。

### 第 6 步：Kiali 里确认流量分配

Kiali → `Graph` → 勾 `Traffic Distribution` → 看 v1/v2 两条线的粗细比。

**判据**：约 8:2。

## 3. 日常任务

### 任务 A：查「服务间 503」到底为什么

```bash
kubectl -n prod-app exec <client-pod> -c istio-proxy -- \
  pilot-agent request GET stats | grep -E '503|upstream_cx'
kubectl -n prod-app logs <client-pod> -c istio-proxy --tail=50 | grep -iE 'no healthy|503'
```

| 日志关键词 | 原因 | 修法 |
|---|---|---|
| `no healthy upstream` | subset 里没 Pod | 检查 label / 副本数 |
| `NR`（no route） | VirtualService 没匹配 | 查 `hosts` 和 `match` |
| `UF`（upstream failure） | 目标端口不通 | 查 Service 的 targetPort |
| `connection refused` | 目标容器没监听 | 查应用 |

**用 Kiali 更快**：`Graph` 里红线 → 点线 → 右侧 `Traffic` 面板显示 `Response Code` 分布和 `Flags`（`NR`/`UF`）。

### 任务 B：故障注入（测试熔断/超时）

```yaml
http:
- fault:
    delay: {percentage: {value: 100}, fixedDelay: 5s}
  route:
  - destination: {host: maven-demo, subset: v1}
```

**判据**：请求全部变成 5 秒才返回。**测试完立刻删掉这条 VS**，否则一直生效。

### 任务 C：开严格 mTLS

```yaml
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: default
  namespace: prod-app
spec:
  mtls:
    mode: STRICT
```

```bash
kubectl apply -f pa.yaml
kubectl -n prod-app get peerauthentication default -o yaml | grep mode
```

**判据**：Kiali 的连线出现锁图标；`istioctl authn tls-check <pod>` 显示 `STRICT`。

**风险**：开了 STRICT 后，**没有 sidecar 的客户端会连不上**（如集群外的、或没注入的 job）。这是最常见的「开了 mTLS 服务就挂」的原因。

### 任务 D：诊断某个 Pod 的 sidecar 配置

```bash
istioctl proxy-status                                  # 所有 sidecar 是否同步
istioctl proxy-config cluster <pod> -n <ns>            # 它认为有哪些上游
istioctl proxy-config route <pod> -n <ns>              # 路由表
istioctl analyze -n <ns>                               # 配置体检（最有价值）
```

**`istioctl analyze` 的输出怎么读**：

| 提示 | 含义 |
|---|---|
| `IST0101: Referenced host not found` | VS 指向了不存在的 host |
| `IST0102: Namespace not enabled for injection` | 该 ns 没开注入 |
| `IST0132: VirtualService is unused` | 定义了但没人用（通常是 host 写错） |

**判据**：`analyze` 无 `Error` 级别提示。

### 任务 E：`TargetDown` 报 `xxx:15020` 反复触发

这是本环境反复出现过的问题。

```bash
# ① 确认是哪个 Pod 的 15020
kubectl get pod -A -o wide | grep <那个IP>

# ② 该 Pod 的 sidecar 是不是在反复重启
kubectl -n <ns> get pod <pod> -o jsonpath='{.status.containerStatuses[?(@.name=="istio-proxy")].restartCount}'; echo

# ③ sidecar 为什么重启
kubectl -n <ns> describe pod <pod> | grep -A5 'istio-proxy'
kubectl -n <ns> logs <pod> -c istio-proxy --previous --tail=30
```

| 根因 | 证据 | 修法 |
|---|---|---|
| 该 ns 根本不需要网格 | 是 `argocd`/`monitoring` 等基础组件 | **取消注入**（任务 F） |
| sidecar 资源不足被 OOM | `Last State: OOMKilled` | 加 sidecar 的 `resources` |
| 探针冲突 | sidecar 的 readiness 与 app 竞争 | 调 `startupProbe` 时间 |
| Pod 本身在频繁重建 | `restartCount` 大 | 先修应用 |

**处置优先级**：**先判断「这个 ns 需不需要网格」**。`argocd`、`monitoring`、`harbor`、`jenkins` 这类基础组件**不需要**，取消注入即根治。

### 任务 F：取消某个 namespace 的注入

```bash
kubectl label ns argocd istio-injection-
kubectl -n argocd rollout restart deploy
kubectl -n argocd get pod -o jsonpath='{.items[0].spec.containers[*].name}'; echo
```

**判据**：容器列表里没有 `istio-proxy`，且 `kubectl -n argocd get pod` 全部 `1/1`（原来是 `2/2`）。

**注意**：`rollout restart` 会重建 Pod。**基础组件重启是安全的**（有 PVC/多副本），但要在业务低峰做。

**完整治理清单**见 [`07-config/注入范围治理.md`](../07-config/注入范围治理.md)。

### 任务 G：Kiali 打不开

```bash
kubectl -n istio-system get pod -l app=kiali
kubectl -n istio-system logs deploy/kiali --tail=50
curl -sk https://kiali.corp.local/kiali/ -o /dev/null -w '%{http_code}\n'
```

| 现象 | 原因 | 修法 |
|---|---|---|
| 502 | Kiali Pod 没起 | 看 logs（常见：连不上 Prometheus） |
| 404 到 `/kiali/` 以外的路径 | `web_root` 前缀 | 必须访问 `/kiali/` |
| 登录页要求 token | Kiali 的 `auth.strategy` 是 `token` | 改 `anonymous` 或接 OIDC |
| 拓扑空白 | Prometheus 里没有 `istio_*` 指标 | 查 Prometheus 的 `istio-mesh` job |

## 4. 权限与角色

Istio 的 CRD 受 K8s RBAC 管：

| 角色 | 权限 |
|---|---|
| `cluster-admin` | 全部 |
| 自建 `istio-reader` | 只读 VS/DR/Gateway |
| 应用 owner | 只能改自己 ns 的 VS/DR |

**建议**：给开发「自己 ns 的 VS/DR 写权限」，别给 cluster 级——一个写错的 VS 会影响整个网格。

## 5. 三条红线

1. **不要给所有 namespace 开注入**。基础组件（argocd/monitoring/harbor/jenkins）注入 sidecar 只会增加故障面，且会产生持续的 `TargetDown` 告警。**只注入需要流量治理的业务 ns。**
2. **不要在没开 `PERMISSIVE` 过渡的情况下直接上 `STRICT`**。没 sidecar 的客户端会全部连接失败。
3. **不要在 VirtualService 里用 `host: maven-demo.prod-app.svc.cluster.local`**。Istio 的 host 匹配对 FQDN 和短名行为不同，混用会导致规则静默不生效。**统一用短名**。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| Pod `1/2` | `describe pod` | sidecar 未就绪 |
| 503 | `logs -c istio-proxy` | NR/UF，见任务 A |
| 灰度不生效 | `get pod --show-labels` | 缺 `version` label |
| `TargetDown :15020` | `get pod -o wide` | 该 ns 不需要网格 |
| mTLS 后连不上 | `istioctl authn tls-check` | 客户端没 sidecar |
| Kiali 空 | `prometheus up{job="istio-mesh"}` | 指标没抓 |

全量手册见 [`06-runbook/Istio服务网格手册.md`](../06-runbook/Istio服务网格手册.md)，注入治理见 [`07-config/注入范围治理.md`](../07-config/注入范围治理.md)。
