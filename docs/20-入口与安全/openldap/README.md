---
title: openldap 总览
service: openldap
type: design
env: [all]
version: 1.5.0
status: active
owner: 高晨光
updated: 2026-12-13
---

# openldap

入口：`https://ldapadmin.corp.local`　｜　命名空间：`—（podman 容器，非 K8s）`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | openldap 1.5.0；phpLDAPadmin 0.9.0 |
| 部署清单 | `scripts/ldap/` |
| 依赖 | 宿主机 podman、`/data/openldap` |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 迁移遗留的 podman 容器，仍被 Keycloak 用作 LDAP 联邦源；K8s 内无对应 workload |

## 文档索引

### 使用与排障（runbook/）

- [LDAP新增用户手册](runbook/LDAP新增用户手册.md) — ① 在 phpLDAPadmin 建人（ou=people，DN 必须是 uid=…）   →   ② 把人塞进一个组（ou=groups）

### 设计文档（design/）

- [OpenLDAP目录](design/OpenLDAP目录.md) — 一套 LDAP 目录给全部业务系统提供认证与组级权限来源：4 个组、12 个账号，组内角色决定 GitLab/Harbor/ArgoCD/Son…

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径

