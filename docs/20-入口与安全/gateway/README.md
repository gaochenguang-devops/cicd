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
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 全部南北向入口；含 Basic Auth 与 IP 白名单；NodePort 已全部改 ClusterIP |

## 文档索引

### 使用与排障（runbook/）

- [流量走向与故障排查](runbook/流量走向与故障排查.md) — 出问题时不要从中间猜，按顺序做三件事：

### 设计文档（design/）

- [访问层与证书](design/访问层与证书.md) — 这是本方案里最需要解释的一条：

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径

