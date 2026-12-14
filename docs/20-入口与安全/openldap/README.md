---
title: openldap 总览
service: openldap
type: design
env: [all]
version: 1.5.0
status: active
owner: Morning
updated: 2026-12-14
---

# openldap

入口：`https://ldapadmin.corp.local`　｜　命名空间：`—（podman 容器，非 K8s）`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | openldap 1.5.0；phpLDAPadmin 0.9.0 |
| 部署清单 | `scripts/ldap/` |
| 依赖 | 宿主机 podman、`/data/openldap` |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 迁移遗留的 podman 容器，仍被 Keycloak 用作 LDAP 联邦源；K8s 内无对应 workload |

## 文档索引

### 说明（01-说明/）

- [openldap-说明](01-说明/openldap-说明.md) — Base DN dc=corp,dc=local、OU 结构、podman 部署、只读同步给 Keycloak

### 使用（03-使用/）

- [openldap-使用手册](03-使用/openldap-使用手册.md) — 加人、改密码、加组、phpLDAPadmin 操作

### 使用与排障（06-排障/）

- [LDAP新增用户手册](06-排障/LDAP新增用户手册.md) — ① 在 phpLDAPadmin 建人（ou=people，DN 必须是 uid=…）   →   ② 把人塞进一个组（ou=groups）

### 设计文档（08-设计/）

- [OpenLDAP目录](08-设计/OpenLDAP目录.md) — 一套 LDAP 目录给全部业务系统提供认证与组级权限来源：4 个组、12 个账号，组内角色决定 GitLab/Harbor/ArgoCD/Son…

### 关联与对接（09-对接/）

- [openldap-对接](09-对接/openldap-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 3 个脚本：安装与变更 1 个、检查 2 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [openldap-运维手册](10-运维/openldap-运维手册.md) — 容器巡检、加人加组、slapcat 备份、已知脏数据清理

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径

