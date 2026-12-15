---
title: gateway 是什么
service: gateway
type: guide
env: [dev, test, prod]
version: 1.2.1
status: active
owner: Morning
updated: 2026-12-15
paths: manifests/gateway-api/
---

# gateway 是什么

## 1. 一句话

**全站唯一的对外入口**：`Gateway/corp` 在 `192.168.200.210:443` 上按域名把请求分给 19 个内部服务，
负责 TLS 终止、80→https 跳转、以及 6 个站点的 Basic Auth。

所有 `*.corp.local` 都从这一个 VIP 进来——**它挂了，全站就都打不开**（包括 Jenkins、Harbor、Grafana、Rancher）。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 一个 IP + 一张证书服务全部站点 | 应用自身的登录鉴权（那是 Keycloak / 各自账户的事） |
| 统一 TLS 终止，后端可以走 http | 七层之外的防护（WAF、限流） |
| 统一的 Basic Auth 兜底（6 个无认证能力的站点） | 细粒度权限（不区分用户，只有「能进/不能进」） |
| 后端变更只改一处，且是声明式资源 | 灰度发布（按比例分流走 Istio VirtualService） |

## 3. 在你这套环境里长什么样

```
浏览器
  │ https://xxx.corp.local:443
  ▼
192.168.200.210  ← MetalLB VIP（corp-pool）
  ▼
Service gateway/corp-istio        ← Istio 按 Gateway 自动创建，不共用 istio-ingressgateway
  ▼
Deployment gateway/corp-istio     ← istio-proxy:1.31.5
  │
  ├─ 12 个站点 ─────────────────→ 后端 Service（ClusterIP）→ Pod
  ├─ 6 个站点（需认证）─────────→ gateway/auth-proxy（nginx + htpasswd）→ 后端
  └─ rancher ───────────────────→ gateway/auth-proxy（https 转发）→ rancher:443
```

| 项 | 值 |
|---|---|
| 实现 | Gateway API v1.2.1 + Istio 1.31.5 |
| 资源 | `GatewayClass: istio`、`Gateway/corp`、19 条 `HTTPRoute` |
| 副本 | `corp-istio` 1；`auth-proxy` 2（滚动期间至少 1 个在线） |
| 命名空间 | `gateway` |
| 对外 | `https://<站点>.corp.local`，统一 `192.168.200.210:443` |
| 证书 | `gateway/gateway-tls`（SAN 覆盖全部在用域名），Gateway listener 引用 |
| 认证 | Basic Auth，用户名 `monitoring`，密码在 `.env` 的 `GATEWAY_BASIC_PASS` |

## 4. 19 个站点

| 域名 | 后端 | 认证 |
|---|---|---|
| gitlab.corp.local | gateway/gitlab-host:80（宿主 192.168.200.12） | — |
| jenkins.corp.local | jenkins/jenkins:80 | — |
| harbor.corp.local | harbor/harbor:80 | — |
| sonar.corp.local | sonar/sonarqube:9000 | — |
| artifactory.corp.local | artifactory/artifactory-router:8082 | — |
| argocd.corp.local | argocd/argocd-server:80 | — |
| keycloak.corp.local | keycloak/keycloak:80 | — |
| ldapadmin.corp.local | gateway/ldapadmin-host:8090（宿主 192.168.200.12） | — |
| grafana.corp.local | monitoring/grafana:3000 | — |
| jaeger.corp.local | tracing/jaeger-ui:16686 | — |
| openproject.corp.local | openproject/openproject-web:80 | — |
| nexus.corp.local | nexus/nexus:8081 | — |
| rancher.corp.local | cattle-system/rancher:443（https） | — |
| longhorn.corp.local | longhorn-system/longhorn-frontend:80 | **Basic** `corp longhorn` |
| prometheus.corp.local | monitoring/prometheus:9090 | **Basic** `corp monitoring` |
| alertmanager.corp.local | monitoring/alertmanager:9093 | **Basic** `corp monitoring` |
| thanos.corp.local | monitoring/thanos-query:10902 | **Basic** `corp monitoring` |
| kibana.corp.local | elk/kibana:5601 | **Basic** `corp elk` |
| kiali.corp.local | istio-system/kiali:20001 | **Basic** `corp kiali` |

## 5. 一个请求怎么进来

```
① 客户端解析 xxx.corp.local → 192.168.200.210
② MetalLB 把 VIP 转给 corp-istio Pod
③ Gateway 的 https listener 用 gateway-tls 完成 TLS 握手
④ Envoy 按 HTTPRoute 的 hostnames 选中对应 vhost
     ├─ 需要认证 → 转 auth-proxy，401 或放行后再转后端
     └─ 不需要   → 直接转 backendRef 指向的 Service
⑤ 80 端口的请求：命中 http-to-https 这条全捕获规则 → 301 到 https
⑥ 没匹配任何 hostname：返回 404（旧 nginx 是 421，属已知差异）
```

## 6. 为什么坚持"统一入口"

- **证书只有一份**：一张 SAN 证书覆盖全部域名，到期只换一个 Secret，19 个站点同时生效。
- **客户端只配一条 hosts / 一条 DNS**：所有 `*.corp.local` 指向 210，加站点不用改客户端。
- **认证和审计只在一层做**：谁进来的、有没有过认证，看一处。
- **加站点是加资源**：新增服务只要写一条 HTTPRoute，不需要重启入口进程（旧方案要改 conf + reload）。

代价是**单点**：`corp-istio` 挂了全站不可用。这是当前环境的取舍——单节点集群，本来也没有第二个节点做高可用。
