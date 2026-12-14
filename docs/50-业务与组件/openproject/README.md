---
title: openproject 总览
service: openproject
type: design
env: [all]
version: 15
status: active
owner: Morning
updated: 2026-12-14
---

# openproject

入口：`https://openproject.corp.local`　｜　命名空间：`openproject`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 15-slim + postgres:16 + memcached:1.6-alpine |
| 部署清单 | `manifests/openproject/` |
| 依赖 | PostgreSQL（5Gi）、assets（4Gi）、Keycloak/LDAP |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | `openproject-seed` Job 执行 `db:migrate`；hostPath 目录属主必须 999 |

## 文档索引

### 说明（01-说明/）

- [openproject-说明](01-说明/openproject-说明.md) — 工作包/项目/角色模型，worker 与 cron 为什么必须单独部署

### 使用（03-使用/）

- [openproject-使用手册](03-使用/openproject-使用手册.md) — 建项目、加成员、建工作包、记工时、邮件不通

### 安装部署（02-安装/）

- [OpenProject部署与集成](02-安装/OpenProject部署与集成.md) — 最后更新：2026-12-01

### 版本升级（04-升级/）

- [OpenProject-15.0.x升级](04-升级/OpenProject-15.0.x升级.md) — 本质是一次 db:migrate + ssets:precompile；迁移不可逆，回退 = 恢复 PG 备份；assets 属主 999

### 回退方案（05-回退/）

- [OpenProject-回退](05-回退/OpenProject-回退.md) — Rails migration 单向，回退=恢复 pg_dump + assets + 同一镜像 tag，三个业务组件必须同版本

### 关联与对接（09-对接/）

- [openproject-对接](09-对接/openproject-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 3 个脚本：安装与变更 3 个、检查 0 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [openproject-运维手册](10-运维/openproject-运维手册.md) — 四部件巡检、worker 最易漏检、备份与恢复顺序

## 缺口

- 无 `06-排障/`：日常操作和排障没有依据

