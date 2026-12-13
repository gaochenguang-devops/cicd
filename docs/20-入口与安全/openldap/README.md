---
title: openldap 总览
service: openldap
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# openldap

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/openldap/` 待确认 |
| 依赖 | 待填 |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 待填 | | |
| test | 待填 | | |
| prod | 待填 | | |

> 环境差异只写进本表，不要把同一篇文档复制成四份。

## 文档索引

### 使用与排障（runbook/）

- [LDAP新增用户手册](runbook/LDAP新增用户手册.md) — ① 在 phpLDAPadmin 建人（ou=people，DN 必须是 uid=…）   →   ② 把人塞进一个组（ou=groups）

### 设计文档（design/）

- [OpenLDAP目录](design/OpenLDAP目录.md) — 一套 LDAP 目录给全部业务系统提供认证与组级权限来源：4 个组、12 个账号，组内角色决定 GitLab/Harbor/ArgoCD/Son…

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径

