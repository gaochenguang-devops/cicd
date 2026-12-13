---
title: gateway 总览
service: gateway
type: design
env: [all]
version: 1.27
status: active
owner: 高晨光
updated: 2026-12-13
---

# gateway

入口：`https://<站点>.corp.local`（20 个域名）`　｜　命名空间：`gateway`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | `nginx:1.27-alpine`，2 副本 |
| 部署清单 | `manifests/gateway/` |
| 依赖 | cert-manager v1.21.3、Keycloak（OIDC 回调）、集群内 DNS |
| 备份覆盖 | 见 `10-平台基础/backup/08-design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 全部南北向入口；含 Basic Auth 与 IP 白名单；NodePort 已全部改 ClusterIP |

## 文档索引

### 说明（01-guide/）

- [gateway-说明](01-guide/gateway-说明.md) — 20 个 corp.local 域名的反代与证书，为什么统一入口

### 使用（03-usage/）

- [gateway-使用手册](03-usage/gateway-使用手册.md) — 加一个域名、改 upstream、nginx -t + reload 不中断

### 使用与排障（06-runbook/）

- [流量走向与故障排查](06-runbook/流量走向与故障排查.md) — 出问题时不要从中间猜，按顺序做三件事：

### 设计文档（08-design/）

- [访问层与证书](08-design/访问层与证书.md) — 这是本方案里最需要解释的一条：

### 关联与对接（09-interop/）

- [gateway-对接](09-interop/gateway-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

## 缺口

- 无 `02-install/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `rollback/`：出问题没有回退路径

