---
title: gateway 总览
service: gateway
type: design
env: [all]
version: 1.27
status: active
owner: Morning
updated: 2026-12-14
---

# gateway

入口：`https://<站点>.corp.local`（20 个域名）`　｜　命名空间：`gateway`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | `nginx:1.27-alpine`，2 副本 |
| 部署清单 | `manifests/gateway/` |
| 依赖 | cert-manager v1.21.3、Keycloak（OIDC 回调）、集群内 DNS |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 全部南北向入口；含 Basic Auth 与 IP 白名单；NodePort 已全部改 ClusterIP |

## 文档索引

### 说明（01-说明/）

- [gateway-说明](01-说明/gateway-说明.md) — 20 个 corp.local 域名的反代与证书，为什么统一入口

### 使用（03-使用/）

- [gateway-使用手册](03-使用/gateway-使用手册.md) — 加一个域名、改 upstream、nginx -t + reload 不中断

### 使用与排障（06-排障/）

- [流量走向与故障排查](06-排障/流量走向与故障排查.md) — 出问题时不要从中间猜，按顺序做三件事：

### 设计文档（08-设计/）

- [访问层与证书](08-设计/访问层与证书.md) — 这是本方案里最需要解释的一条：

### 关联与对接（09-对接/）

- [gateway-对接](09-对接/gateway-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 4 个脚本：安装与变更 1 个、检查 3 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [gateway-运维手册](10-运维/gateway-运维手册.md) — 19 站回归、配置三步入库、单站 502 分流定位、证书到期

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径

