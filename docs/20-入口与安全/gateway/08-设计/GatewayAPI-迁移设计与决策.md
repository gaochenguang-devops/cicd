---
title: Gateway API 迁移设计与决策
service: gateway
type: design
env: [all]
version: 1.2.1
status: active
owner: Morning
updated: 2026-12-15
paths: manifests/gateway-api/
---

# Gateway API 迁移设计与决策

## 1. 为什么换

旧入口是手写的 `nginx.conf`：19 个 server 块、后端**硬编码 ClusterIP**、加站点要改配置 + 重启 reload。
问题不在 nginx 本身，而在**它不是 K8s 原生的**：

| 痛点 | 具体表现 |
|---|---|
| 后端地址要人肉维护 | ClusterIP 写死在 conf 里，Service 重建就要改配置 |
| 加站点是"改配置文件" | 不是声明式资源，没有 status、没有 diff、没有 API 可查 |
| 不能用 Gateway API 生态 | TLS 证书、路由、重定向都靠 nginx 语法自己拼 |
| 26 个域名靠一份 383 行 conf | 谁改了哪一行，git diff 才能看出来 |

目标：**入口用 K8s 官方声明式资源表达**，路由随服务一起交付，加一个站点 = 加一个 HTTPRoute。

## 2. 为什么是 Gateway API 而不是 Ingress

Ingress 只解决"host + path → Service"，且注解各家不同（nginx.ingress.kubernetes.io/*）。
Gateway API 是 Ingress 的官方继任者，天然分层：

```
GatewayClass（谁来实现）→ Gateway（监听什么、证书、VIP）→ HTTPRoute（哪个域名去哪）
```

对应本次：`GatewayClass: istio` → `Gateway/corp`（210 + 80/443 + TLS）→ 19 条 HTTPRoute。
跨命名空间授权、状态条件（Accepted / ResolvedRefs / Programmed）都是标准字段，不靠注解。

## 3. 为什么选 Istio 当实现（而不是 Traefik / NGF / Envoy Gateway）

| 候选 | 结论 | 原因 |
|---|---|---|
| **Istio 1.31** | **采用** | 集群里已跑 istiod + ingressgateway，镜像齐全；CRD 一装，istiod **自动注册 `GatewayClass: istio`**，不加任何新镜像 |
| Traefik | 否 | 要新装 controller + 新镜像；服务器访问 GitHub 12s 超时，拉镜像风险不可控 |
| ingress-nginx | 否 | 只实现 Ingress，不是 Gateway API 实现 |
| nginx-gateway-fabric | 否 | 新 controller + 新镜像，同样的拉取风险；Basic Auth 虽原生支持，但整体收益不抵风险 |

关键实测发现：**Istio 会为每个 Gateway 创建独立的 Service 和 Deployment（`<gw-name>-istio`），
不复用 `istio-ingressgateway`**。所以：

- 新入口可以挂在 202 上与原 210 并行验证，物理隔离
- 切换只是把 `corp-istio` 的 VIP 换成 210，`istio-ingressgateway`（200）自始至终没被碰过
- 回滚只是把 VIP 换回去

## 4. 为什么认证单独抽一个 auth-proxy

这是本次最花时间的决策，三条路都试过或评估过：

**① EnvoyFilter 注入 `envoy.filters.http.basic_auth`（首选，实测定为不可行）**

Envoy 有原生 basic_auth filter，立场诱人。但 Istio 1.31 内置的 proto **没有 `disabled` 字段**，
无法按 vhost 关闭；只要注入就作用于全部 19 个 vhost。用 `applyTo: HTTP_ROUTE` + MERGE 去关，
Istio 校验丢弃 value、但仍执行 MERGE，把路由表写坏（全站 404）。详见 `06-排障/GatewayAPI-迁移排障.md` §1。

**② 让后端自己认证（部分可行，不彻底）**

prometheus / alertmanager / thanos 支持 `--web.config.file`，kiali 可切 `auth.strategy: token`。
但 Longhorn UI 无登录能力、Kibana 关着 xpack.security——这两个必须外部兜。
而且逐个改启动参数会动到 Prometheus（监控中断）与 ELK（安全模型变更），收益不抵风险。

**③ 独立的认证中间件（采用）**

`gateway/auth-proxy`：一个 nginx Deployment（2 副本），挂旧 gateway 的 `htpasswd`（**apr1，原样复用、密码不变、Realm 不变**），
只服务 6 个需要认证的站点 + Rancher 的 https 转发。

边界很清晰：

- 它**不监听 443、不持有证书、不是入口**——TLS 和路由都在 Gateway API 上
- 6 条 HTTPRoute 的 backendRef 指向它，其余 13 条直连后端
- 删掉它只影响 6 个站点的认证，不影响入口本身

## 5. Rancher 的 https 上游

原 nginx 用 `proxy_pass https://` + `proxy_ssl_server_name off` + `proxy_ssl_verify off`。
Gateway API **standard channel 没有 BackendTLSPolicy**（属 experimental），所以 Gateway 无法直接对 https 后端做 TLS。

评估后选择：**让 auth-proxy 兼做 Rancher 的 TLS 转发**（`20-auth-proxy.yaml` 里的 rancher server 块）。
理由：零新增组件、行为与旧配置逐字等价；而装 experimental CRD + 给 Rancher 的 Service 加 `appProtocol`
存在被 Rancher helm reconcile 覆盖的风险。

## 6. 切换策略与回滚

**双 VIP 旁路验证 → 一次性切**：

1. 新入口先挂在 MetalLB 分到的 202
2. 19 站点 × {无凭据, 带凭据} 与旧 210 四组比对，全部一致才动
3. 旧 gateway 让出 210（挪到 213）→ Gateway 声明占用 210 → 确认 `server: istio-envoy`
4. 旧 nginx 缩到 0，**Deployment/Service 保留**，随时可回滚

回滚路径（`scripts/gateway/552-rollback-gateway-api.sh`）：Gateway 让出 210 → 旧 svc 改回 210 → 起 2 副本。
因为两个 Secret（证书、htpasswd）始终共用，回滚不需要重建任何凭据。

## 7. 与旧方案的能力对照

| 能力 | 旧 nginx | Gateway API（当前） |
|---|---|---|
| TLS 终止 | nginx 加载证书文件 | Gateway listener 引用 `gateway-tls` Secret |
| 80 → 443 | 每个 server 块单独写 | 一条全捕获 HTTPRoute + `RequestRedirect` |
| 按域名路由 | server_name + proxy_pass | HTTPRoute hostnames + backendRef |
| Basic Auth | `auth_basic` 指令 | auth-proxy（6 站点） |
| 加站点 | 改 conf + reload | 加一个 HTTPRoute（热生效） |
| 后端寻址 | 硬编码 ClusterIP | Service 名 + EDS |
| 状态可观测 | 无 | Gateway/HTTPRoute 的 conditions |
| 未匹配域名 | 421 | 404（标准行为，语义更准） |
