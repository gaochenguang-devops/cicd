---
title: gateway 总览
service: gateway
type: design
env: [all]
version: 1.2.1
status: active
owner: Morning
updated: 2026-12-15
---

# gateway

入口：`https://<站点>.corp.local`（19 个域名）`　｜　命名空间：`gateway`

> 2026-12-15 完成迁移：入口由**手写 nginx.conf** 改为 **K8s 官方 Gateway API（Gateway + HTTPRoute，Istio 实现）**，
> 对外 VIP 仍是 `192.168.200.210:443`，19 个域名行为一一对齐。旧 nginx 已缩容到 0，仅留作回滚。

## 快速信息

| 项 | 值 |
|---|---|
| 实现 | Gateway API v1.2.1（standard）+ Istio 1.31.5 |
| 核心资源 | `Gateway/corp`（ns `gateway`）、19 条 `HTTPRoute`、`auth-proxy` 认证中间件 |
| 部署清单 | `manifests/gateway-api/`（现行）；`manifests/gateway/`（旧 nginx，已停用） |
| 脚本 | `scripts/gateway/550-apply` / `551-verify` / `552-rollback` |
| 依赖 | MetalLB（VIP）、cert-manager（`gateway-tls`）、istiod（GatewayClass `istio`）、Keycloak（OIDC 回调） |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 全部南北向入口；6 站点 Basic Auth；NodePort 已全部改 ClusterIP |

## 文档索引

### 说明（01-说明/）

- [gateway-说明](01-说明/gateway-说明.md) — 19 个 corp.local 域名怎么进来、19 条 HTTPRoute 怎么分

### 使用（03-使用/）

- [gateway-使用手册](03-使用/gateway-使用手册.md) — 加一个站点（写 HTTPRoute）、改后端、80 跳转、认证开关

### 排障（06-排障/）

- [流量走向与故障排查](06-排障/流量走向与故障排查.md) — 按层定位：VIP → Envoy → auth-proxy → 后端
- [GatewayAPI-迁移排障](06-排障/GatewayAPI-迁移排障.md) — 迁移期 7 个真实坑：basic_auth 不可 per-vhost、backendRef 少 namespace、sectionName、daemon 重复、探针 404、421→404、切 VIP

### 设计文档（08-设计/）

- [GatewayAPI-迁移设计与决策](08-设计/GatewayAPI-迁移设计与决策.md) — 为什么 Gateway API、为什么 Istio、为什么认证单独抽 auth-proxy、为什么 Rancher 走 TLS 转发
- [访问层与证书](08-设计/访问层与证书.md) — 证书 SAN 覆盖、Secret 挂载与轮换

### 关联与对接（09-对接/）

- [gateway-对接](09-对接/gateway-对接.md) — 上下游与对端地址、断了什么症状、逐条自检命令

### 运维（10-运维/）

- [gateway-运维手册](10-运维/gateway-运维手册.md) — 19 站回归、单站 5xx 分流定位、证书到期、回滚

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 安装/验证/回滚，含执行前提与最小示例

## 缺口

- 无 `02-安装/`：CRD 安装到 19 站上线已由 `550-apply-gateway-api.sh` 固化，尚未拆成逐步文档
- 无 `05-回退/`：回滚已脚本化（552），文档待补
