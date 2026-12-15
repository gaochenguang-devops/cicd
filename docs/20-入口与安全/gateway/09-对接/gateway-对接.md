---
title: gateway 对接
service: gateway
type: interop
env: [all]
version: 1.2.1
status: active
owner: Morning
updated: 2026-12-15
paths:
  - manifests/gateway-api/
  - scripts/gateway/
---

# gateway 对接

## 1 我在链路里的位置

**L2 入口，全站唯一的外部入口。** 上游是浏览器，下游是 19 个后端（2 个是宿主进程）。

```
浏览器 ──► 192.168.200.210:443 ──► Gateway/corp（corp-istio，istio-proxy）
                                      │ HTTPRoute hostnames 匹配
                                      ├─► 13 个后端直连（集群内 Service）
                                      ├─► 6 个经 auth-proxy（Basic Auth）
                                      └─► 2 个宿主后端（gitlab:80、ldapadmin:8090，经无 selector Service）
```

## 2 上下游

| 方向 | 对象 | 契约 | 说明 |
|---|---|---|---|
| 上游 | 用户浏览器 | HTTPS 443，SNI | 内部 CA 签发，客户端需信任 CA |
| 上游 | CoreDNS / hosts | `*.corp.local → 192.168.200.210` | DNS 错则打不到我 |
| 上游（控制面） | istiod | xDS | istiod 挂了我仍能用旧配置服务，但无法新增/修改路由 |
| 上游（控制面） | MetalLB | VIP `192.168.200.210` | speaker 挂了我仍在，但 VIP 可能无 ARP 应答 |
| 下游 | 19 个后端 | HTTP / HTTPS | 见第 3 节 |
| 下游 | Keycloak | 间接（登录跳转必经我） | 回调 URI 必须与外部域名一致 |
| 被监控 | Prometheus | 未直接抓 corp-istio 指标 | 缺口：可抓 `:15020/stats/prometheus` |

## 3 后端对照

| 域名 | 后端（ns/svc:port） | 协议 | Basic | 备注 |
|---|---|---|---|---|
| gitlab | gateway/gitlab-host:80 | http | ✗ | 无 selector，Endpoint 指宿主 192.168.200.12:80 |
| jenkins | jenkins/jenkins:80 | http | ✗ | → 容器 8080 |
| harbor | harbor/harbor:80 | http | ✗ | → harbor nginx → core 8080 |
| sonar | **sonar**/sonarqube:9000 | http | ✗ | ns 是 sonar，不是 sonarqube |
| artifactory | artifactory/artifactory-router:8082 | http | ✗ | — |
| argocd | argocd/argocd-server:80 | http | ✗ | — |
| keycloak | keycloak/keycloak:80 | http | ✗ | — |
| ldapadmin | gateway/ldapadmin-host:8090 | http | ✗ | 无 selector，Endpoint 指宿主 192.168.200.12:8090 |
| longhorn | longhorn-system/longhorn-frontend:80 | http | ✓ | realm `corp longhorn` |
| prometheus | monitoring/prometheus:9090 | http | ✓ | realm `corp monitoring` |
| alertmanager | monitoring/alertmanager:9093 | http | ✓ | 同上 |
| thanos | monitoring/thanos-query:10902 | http | ✓ | 同上 |
| kibana | **elk**/kibana:5601 | http | ✓ | realm `corp elk` |
| kiali | **istio-system**/kiali:20001 | http | ✓ | realm `corp kiali` |
| grafana | monitoring/grafana:3000 | http | ✗ | Grafana 自身登录 |
| jaeger | **tracing**/jaeger-ui:16686 | http | ✗ | — |
| rancher | cattle-system/rancher:443 | **https** | ✗ | 经 auth-proxy 做 TLS 转发（`proxy_ssl_verify off`） |
| openproject | openproject/openproject-web:80 | http | ✗ | — |
| nexus | nexus/nexus:8081 | http | ✗ | — |

> 所有认证站点在 HTTPRoute 里的 backendRef 都指向 `gateway/auth-proxy:80`，由它带 Basic Auth 再转发给真实后端。

## 4 外部依赖（少一个就出问题）

| 依赖 | 用途 | 缺了会怎样 |
|---|---|---|
| `gateway/gateway-tls`（Secret） | listener 证书 | Gateway 报 `ResolvedRefs=False`，443 无法握手 |
| `gateway/gateway-basic-auth`（Secret） | htpasswd | auth-proxy 启动失败，6 个认证站点 502 |
| `GatewayClass: istio` | 实现绑定 | Gateway 不 Accepted，无 Service 无 VIP |
| MetalLB `corp-pool` | VIP 分配 | `corp-istio` 停在 `<pending>` |
| `ReferenceGrant: allow-httproutes-to-auth-proxy` | 跨 ns 引用 | 6 个认证站点 500 + `ResolvedRefs=False` |
| CoreDNS `corp.hosts` | 集群内解析 | 集群内互相调域名会失败（外部浏览器不受影响） |

## 5 自检命令

```bash
# 入口身份（应返回 server: istio-envoy）
curl -kI https://harbor.corp.local/ | grep -i ^server:

# Gateway 状态
kubectl -n gateway get gateway corp
kubectl -n gateway get svc corp-istio -o wide

# 全部路由挂载情况
kubectl get httproute -A

# 认证中间件
kubectl -n gateway get deploy auth-proxy
kubectl -n gateway exec deploy/auth-proxy -- cat /etc/nginx/auth/htpasswd | cut -d: -f1

# 一键回归 19 站
GATEWAY_BASIC_PASS=__GATEWAY_BASIC_PASS__ bash scripts/gateway/551-verify-gateway-api.sh
```

## 6 断了的症状对照

| 现象 | 大概率原因 | 先看 |
|---|---|---|
| 全部站点超时 | VIP 没宣告 / corp-istio Pod 挂了 | `kubectl -n gateway get svc,pod` |
| 全部站点 404 | Gateway 没有 Accepted 的 listener / 路由全丢 | `kubectl get gateway,httproute -A` |
| 单站点 404 | 缺该域名的 HTTPRoute | `kubectl get httproute -A \| grep <域名>` |
| 6 个认证站点 401 但密码对 | auth-proxy 挂 / htpasswd 变了 | `kubectl -n gateway logs deploy/auth-proxy` |
| 6 个认证站点 500 | ReferenceGrant 或 backendRef ns 错 | 路由 status `ResolvedRefs` |
| 证书告警 | `gateway-tls` 过期或 SAN 不含该域名 | `openssl s_client -servername <域名>` |
| 浏览器能开、Pod 内不行 | CoreDNS `corp.hosts` 缺行 | Pod 内 `getent hosts <域名>` |

## 7 变更时需要通知谁

| 我改了什么 | 需要同步的方 |
|---|---|
| 新增/删除域名 | 客户端 hosts（三处）、证书 SAN、Keycloak 的 redirect URI（若该站点走 OIDC） |
| 改某站点后端 | 该产品负责人（可能影响其健康检查路径） |
| 改 Basic Auth 密码 | 所有持有凭据的人与脚本（`.env` 的 `GATEWAY_BASIC_PASS`） |
| 改 VIP | MetalLB 池、DNS 三处、防火墙白名单、所有 CI 里写死 `192.168.200.210` 的地方 |
| 改 listener 端口 | 所有 HTTPRoute 的 `sectionName`、客户端 URL |
