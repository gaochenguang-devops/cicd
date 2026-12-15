---
title: Gateway API 迁移排障
service: gateway
type: runbook
env: [all]
version: 1.2.1
status: active
owner: Morning
updated: 2026-12-15
paths: manifests/gateway-api/
---

# Gateway API 迁移排障

这 7 个坑都是 2026-12-15 从 nginx gateway 迁到 Gateway API 时**真实撞上的**，报错现象与 nginx 时代完全不同，
逐条记下现象 → 判断 → 修法，下次不用再摸索。

## 0. 先分清是哪一层

```
curl -k -D - https://<站点>.corp.local/
        │
        ├─ server: istio-envoy  → 请求已进入 Gateway，问题在 Envoy 或它到后端的链路
        ├─ server: nginx        → 打到了 auth-proxy（6 个认证站点 / rancher 的正常路径）
        └─ 无响应/超时          → VIP、MetalLB、证书这一类
```

判定路由是否正确挂上，只看两个条件，缺一不可：

```bash
kubectl -n <ns> get httproute <name> \
  -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {end}{"\n"}'
# 期望：Accepted=True ResolvedRefs=True
```

## 1. ★ 500 + 全站 404：Envoy basic_auth 的 per-route 关闭根本不存在

**现象**：给 EnvoyFilter 插入 `envoy.filters.http.basic_auth` 并希望"只对 6 个站点生效"，用 `BasicAuthPerRoute` 的
`disable: true` 逐 vhost 关闭其余 13 个。结果：

- 无凭据访问任何站点 → 401（filter 全局生效，符合预期）
- 带正确凭据访问 prometheus → **404**（不是 200）
- 不认证的 grafana / harbor / argocd 带上假凭据 → **401**（本该放行）

**判断**：`kubectl apply` 时 Istio 报警

```
Warning: can't unmarshal Any nested proto BasicAuth: unknown field "filter_enabled"
Warning: can't unmarshal Any nested proto BasicAuthPerRoute: unknown field "disable"
```

Istio 1.31 内置的 basic_auth proto 里**没有** `disable`/`disabled` 字段，校验失败后该 patch 的 value 被丢弃；
而 `applyTo: HTTP_ROUTE` 的 MERGE 仍被执行，结果把每个 vhost 的 route 写坏 → 全站 404。

**结论**：Gateway API 下**无法**用 EnvoyFilter 做"只保护部分站点"的 Basic Auth。要么全站保护，要么换实现。

**最终解法**：把认证抽成 `gateway/auth-proxy` 中间件（见 `manifests/gateway-api/20-auth-proxy.yaml`），
由 HTTPRoute 决定谁走它。入口、TLS、路由仍在 Gateway API 上，nginx 只做 6 个站点的 auth + 转发。

## 2. ★ ResolvedRefs=False：跨 ns 的 backendRef 少写了 namespace

**现象**：HTTPRoute 建好，状态 `Accepted=True ResolvedRefs=False`，访问返回 500，message 是：

```
backend(auth-proxy.monitoring.svc.cluster.local) not found
```

**判断**：backendRef 没写 `namespace` 时，默认解析到**路由所在命名空间**。路由在 `monitoring`，
它去找的是 `monitoring/auth-proxy`，而组件在 `gateway`。

**修法**：两件事都要做，缺一半仍然失败。

```yaml
# 1) backendRef 显式指定命名空间
backendRefs: [{ name: auth-proxy, namespace: gateway, port: 80 }]
```

```yaml
# 2) 在 gateway 命名空间建 ReferenceGrant，from 覆盖来源 ns
kind: ReferenceGrant
metadata: { name: allow-httproutes-to-auth-proxy, namespace: gateway }
spec:
  from:
    - { group: gateway.networking.k8s.io, kind: HTTPRoute, namespace: monitoring }
    - { group: gateway.networking.k8s.io, kind: HTTPRoute, namespace: elk }
  to:
    - { group: "", kind: Service, name: auth-proxy }
```

## 3. ★ 80 端口不跳转：业务 HTTPRoute 没写 sectionName

**现象**：https 正常，但 `http://grafana.corp.local` 返回 302 到 `/login`（业务响应），不是 301 到 https。
而 `http://any.corp.local` 反而正确 301。

**判断**：业务的 HTTPRoute 只写了 `parentRefs: [{name: corp}]`，没限定 listener，于是**同时挂到 80 和 443**。
80 上有业务 route 时，请求被路由走，轮不到 `http-to-https` 那条全捕获规则。

**修法**：业务路由一律 `sectionName: https`；只有 `30-routes-redirect.yaml` 挂 `sectionName: http`。

## 4. ★ auth-proxy 起不来：daemon 指令重复

**现象**：Pod `CrashLoopBackOff`，日志 `nginx: [emerg] "daemon" directive is duplicate in /etc/nginx/nginx.conf:2`，
但配置文件里只写了一处 `daemon off;`。

**判断**：官方 `nginx` 镜像的 CMD 是 `nginx -g "daemon off;"`，配置里再写一次就是重复。

**修法**：**配置里不要写 `daemon off;`**，交给镜像 CMD。顺带 `worker_connections` 不要超过 1024（容器 ulimit）。

## 5. ★ auth-proxy 一直 0/1：探针 404

**现象**：容器 Running 但 `0/1`，restart 计数在涨；`kubectl logs` 里反复出现
`"GET /healthz HTTP/1.1" 404`。

**判断**：kubelet 的 httpGet 探针用 **Pod IP**、不带 Host 头，命中 `default_server`（返回 404），
而不是某个 `server_name` 的 `/healthz`。

**修法**：探针改 `tcpSocket: {port: 80}`；或给 default_server 也加 `/healthz`。

## 6. 未匹配域名从 421 变 404

**现象**：`curl -k https://nope.corp.local/ --resolve ...:443:210` 以前 421，现在 404。

**判断**：这是 Gateway API / Envoy 的标准行为（没有匹配的 hostname 就是 404），语义上比 421 更准确。
**无需修**，已知差异，记录在此。

## 7. 切 VIP 的正确姿势（双 VIP 旁路验证）

不要在 210 上直接改。做法是让新旧入口**同时在线**，用 `curl --resolve` 指定 IP 做 A/B：

```bash
# 新入口在 202 上验证，旧入口 210 继续服务，互不影响
curl -k -o /dev/null -w '%{http_code}' --resolve prometheus.corp.local:443:192.168.200.202 https://prometheus.corp.local/
curl -k -o /dev/null -w '%{http_code}' --resolve prometheus.corp.local:443:192.168.200.210 https://prometheus.corp.local/
```

19 站点、无凭据 + 带凭据四组全一致后才切。切换顺序（每个动作都要等状态到位再下一步）：

```bash
# 1) 旧 gateway 让出 210
kubectl -n gateway patch svc gateway -p '{"metadata":{"annotations":{"metallb.universe.tf/loadBalancerIPs":"192.168.200.213"}}}'
# 2) Gateway 声明占用 210（Istio 会同步到 Service corp-istio）
kubectl -n gateway patch gateway corp --type=merge -p '{"spec":{"addresses":[{"type":"IPAddress","value":"192.168.200.210"}]}}'
# 3) 确认 210 上 server 头已是 istio-envoy
curl -k -s -I --resolve harbor.corp.local:443:192.168.200.210 https://harbor.corp.local/ | grep -i ^server:
# 4) 旧 nginx 缩到 0（资源保留，可回滚）
kubectl -n gateway scale deploy/gateway --replicas=0
```

回滚用 `scripts/gateway/552-rollback-gateway-api.sh`：Gateway 让出 210 挂到 212 → 旧 svc 改回 210 → 起 2 副本。

## 8. 常用诊断命令

```bash
# Gateway 是否被 Istio 接管
kubectl -n gateway get gateway corp -o jsonpath='{.status.conditions[*].type}={.status.conditions[*].status}{"\n"}'

# Envoy 里实际存在哪些 vhost
POD=$(kubectl -n gateway get pod -l gateway.networking.k8s.io/gateway-name=corp -o name | head -1 | cut -d/ -f2)
istioctl proxy-config route "$POD.gateway" -n gateway -o json | grep -o '"name": "[^"]*corp.local:443"' | sort -u

# 某个域名的路由挂在哪个 cluster 上
istioctl proxy-config route "$POD.gateway" -n gateway --name <站点>.corp.local:443 -o json | grep cluster

# auth-proxy 自身是否通（绕过 Gateway，直接打 Service）
IP=$(kubectl -n gateway get svc auth-proxy -o jsonpath='{.spec.clusterIP}')
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: prometheus.corp.local' http://$IP/    # 期望 401
```
