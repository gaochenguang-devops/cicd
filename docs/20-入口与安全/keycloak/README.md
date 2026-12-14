---
title: keycloak 总览
service: keycloak
type: design
env: [all]
version: 26.6
status: active
owner: Morning
updated: 2026-12-14
---

# keycloak

入口：`https://keycloak.corp.local`　｜　命名空间：`keycloak`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 26.6（`library/keycloak:26.6`）+ postgres:16 |
| 部署清单 | `manifests/keycloak/` |
| 依赖 | openldap（:389 联邦）、PostgreSQL（PVC `keycloak-pg` 5Gi） |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | `corp` realm，4 个 OIDC client（gitlab/argocd/harbor/jenkins 等） |

## 文档索引

### 说明（01-说明/）

- [keycloak-说明](01-说明/keycloak-说明.md) — corp realm、OIDC client、与 LDAP 联邦的只读关系

### 使用（03-使用/）

- [keycloak-使用手册](03-使用/keycloak-使用手册.md) — 加 client、改回调、排登录 500 与无限跳转

### 设计文档（08-设计/）

- [统一身份SSO-Keycloak](08-设计/统一身份SSO-Keycloak.md) — OpenLDAP (dc=corp,dc=local, 389)

### 关联与对接（09-对接/）

- [keycloak-对接](09-对接/keycloak-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 3 个脚本：安装与变更 3 个、检查 0 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [keycloak-运维手册](10-运维/keycloak-运维手册.md) — realm/client 变更流程、LDAP 联邦巡检、重启影响面

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径
- 无 `06-排障/`：日常操作和排障没有依据

