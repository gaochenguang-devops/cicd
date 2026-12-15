# ⚠️ 已停用：旧 nginx 入口

**2026-12-15 起，`.210` 入口由 [`manifests/gateway-api/`](../gateway-api/) 接管**（Gateway API + Istio），
本目录的 nginx 方案已 `scale 0`，**不要用它做任何新增变更**。

## 保留原因

仅用于**回滚**。`scripts/gateway/552-rollback-gateway-api.sh` 依赖这里的 Deployment / Service / ConfigMap / Secret 仍然存在。

## 当前状态

| 资源 | 状态 |
|---|---|
| `Deployment/gateway` | replicas **0**（保留可回滚） |
| `Service/gateway`（LoadBalancer） | EXTERNAL-IP 已改 **192.168.200.213**（让出 210 给 corp-istio） |
| `ConfigMap/gateway-nginx-conf` | 保留（383 行，19 个 server 段） |
| `Secret/gateway-tls` | **仍在用**（Gateway listener 引用，不是旧方案专属，绝不能删） |
| `Secret/gateway-basic-auth` | **仍在用**（auth-proxy 挂载，绝不能删） |

## 文件说明

| 文件 | 内容 |
|---|---|
| `00-namespace-host-endpoints.yaml` | namespace + 两个无 selector Service（gitlab-host、ldapadmin-host）及其 Endpoints → 宿主 192.168.200.12 |
| `20-nginx-config.yaml` | 全量 nginx.conf（19 个 server 段、统一 TLS、6 站 Basic Auth、默认 421、80→301） |
| `30-deployment-service.yaml` | nginx Deployment（含 reloader sidecar）+ LoadBalancer Service |
| `40-coredns-corp-zone.yaml` | CoreDNS `corp.local` zone（仍生效，与入口实现无关） |

> `40-coredns-corp-zone.yaml` 不属于入口方案，**不要因为"这个目录废了"而删它**。

## 想看现在的入口

→ [`manifests/gateway-api/README.md`](../gateway-api/README.md)
→ [`docs/20-入口与安全/gateway/08-设计/GatewayAPI-迁移设计与决策.md`](../../docs/20-入口与安全/gateway/08-设计/GatewayAPI-迁移设计与决策.md)
