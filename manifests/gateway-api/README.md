# gateway-api —— 南北向入口（K8s 官方 Gateway API）

全站 `*.corp.local` 的唯一入口。2026-12-15 由 `manifests/gateway/`（手写 nginx.conf，19 个 server 块）迁移而来，
入口从 **nginx Deployment** 换成 **Gateway API + Istio**，对外 VIP 仍是 `192.168.200.210:443`，19 个域名行为一一对齐。

## 文件与应用顺序

| 文件 | 内容 | 说明 |
|---|---|---|
| `00-crds.yaml` | Gateway API v1.2.1 standard channel 的 5 个 CRD | 已装则跳过；来源 `kubernetes-sigs/gateway-api` release v1.2.1 `standard-install.yaml` |
| `10-gateway.yaml` | `Gateway/corp`（ns `gateway`） | 声明 VIP 210、80/443 两个 listener、TLS 终止引用 `gateway-tls` |
| `20-auth-proxy.yaml` | 认证中间件：ConfigMap + Deployment + Service + ReferenceGrant | 6 个无自认证能力的站点 + Rancher 的 https 上游 |
| `30-routes-redirect.yaml` | `HTTPRoute/http-to-https` | 80 一律 301 到 https |
| `31-routes-public.yaml` | 13 条 HTTPRoute | 无需认证的 12 个业务 + rancher |
| `32-routes-auth.yaml` | 6 条 HTTPRoute | 全部指向 `gateway/auth-proxy` |

一次性应用：

```bash
bash scripts/gateway/550-apply-gateway-api.sh      # 幂等
bash scripts/gateway/551-verify-gateway-api.sh     # 19 站点回归 + diff
bash scripts/gateway/552-rollback-gateway-api.sh   # 回滚到 nginx
```

## 落地形态

```
浏览器 → 192.168.200.210:443
        ↓ MetalLB（corp-pool）
   Service gateway/corp-istio（Istio 按 Gateway 自动创建，不共用 istio-ingressgateway）
        ↓
   Deployment gateway/corp-istio（istio-proxy:1.31.5，1 副本）
        ├─ 12 站点 → 直连后端 Service
        ├─ 6 站点  → gateway/auth-proxy（Basic Auth）→ 后端
        └─ rancher → gateway/auth-proxy（TLS 转发）→ rancher:443
```

## 必须知道的约束

1. **业务 HTTPRoute 必须写 `sectionName: https`**。不写就会同时挂到 80 端口，该域名的 http 请求会被业务处理而不是 301 跳转。
2. **跨命名空间 backendRef 必须显式写 `namespace: gateway`**，且 `20-auth-proxy.yaml` 里的 ReferenceGrant 要覆盖来源命名空间。少了任意一半都会报 `ResolvedRefs=False`，表现为 500。
3. **不要在 auth-proxy 的 nginx.conf 里写 `daemon off;`**。官方镜像 CMD 已带 `-g "daemon off;"`，重复会 `[emerg] "daemon" directive is duplicate` 崩溃。
4. **auth-proxy 的探针用 tcpSocket**。kubelet 用 Pod IP 访问 `/healthz` 会命中 default_server 的 404，httpGet 探针永远不 Ready。
5. `gateway-tls` / `gateway-basic-auth` 两个 Secret 沿用旧 gateway 的，**不要删**；回滚路径依赖它们。
6. 旧 `manifests/gateway/` 保留但已停用（`deploy/gateway` 缩容到 0，Service 挂在 213），仅在回滚时使用。

## 与旧方案的行为差异

| 项 | 旧 nginx | 现在 |
|---|---|---|
| 未匹配域名 | 421 | 404（Gateway API 默认，语义更准确） |
| 请求体上限 | 全局 1G（kiali 64M） | Envoy 默认不限制，比旧配置更宽松 |
| 后端寻址 | 硬编码 ClusterIP | 直接引 Service 名（EDS），无需维护 IP |
| 加一个站点 | 改 nginx.conf + 重启 + reload | 加一个 HTTPRoute，热生效 |
