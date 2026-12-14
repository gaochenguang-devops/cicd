---
title: artifactory 总览
service: artifactory
type: design
env: [all]
version: 7.104.7
status: active
owner: Morning
updated: 2026-12-14
---

# artifactory

入口：`https://artifactory.corp.local`　｜　命名空间：`artifactory`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 7.104.7（`artifactory-oss`）+ postgres:16 |
| 部署清单 | `manifests/artifactory/` |
| 依赖 | PostgreSQL（PVC 5Gi）、PVC `artifactory-data` 20Gi |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 与 Nexus 并存，承载 `build-artifacts` 归档（已 37 个版本） |

## 文档索引

### 说明（01-说明/）

- [artifactory-说明](01-说明/artifactory-说明.md) — 构建产物归档，以及与 Nexus 的分工边界

### 使用（03-使用/）

- [artifactory-使用手册](03-使用/artifactory-使用手册.md) — 上传、取回核 md5、AQL 查旧版、删除后跑 GC

### 使用与排障（06-排障/）

- [JFrog制品库使用手册](06-排障/JFrog制品库使用手册.md) — 把它想成公司内部的软件包网盘：CI 每构建一次，就往里放一个"这次交付了什么"的证据包（jar + 校验文件 + 说明），以后要回滚、要审计、要…

### 关联与对接（09-对接/）

- [artifactory-对接](09-对接/artifactory-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 2 个脚本：安装与变更 1 个、检查 1 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [artifactory-运维手册](10-运维/artifactory-运维手册.md) — OSS 版能力边界下的运维、制品清理与 GC、LDAP 认证排查

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径

