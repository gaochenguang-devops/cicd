---
title: nexus 总览
service: nexus
type: design
env: [all]
version: latest
status: active
owner: Morning
updated: 2026-12-14
---

# nexus

入口：`https://nexus.corp.local`　｜　命名空间：`nexus`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | `nexus3:latest`（无固定版本号） |
| 部署清单 | `manifests/nexus/` |
| 依赖 | PVC `nexus-data` 10Gi（StorageClass `local-nexus`） |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 单副本 + hostPath，无 HA；`latest` 无版本锚点，回退只能靠 digest 或快照 |

## 文档索引

### 说明（01-说明/）

- [nexus-说明](01-说明/nexus-说明.md) — Maven 依赖代理、proxy/hosted/group 三种仓库

### 使用（03-使用/）

- [nexus-使用手册](03-使用/nexus-使用手册.md) — 配 mirrorOf=*、验证缓存命中、清缓存腾空间

### 安装部署（02-安装/）

- [Nexus制品仓库](02-安装/Nexus制品仓库.md) — 清单与脚本：manifests/nexus/00-base.yaml、manifests/nexus/10-deploy.yaml、script…

### 回退方案（05-回退/）

- [Nexus-回退](05-回退/Nexus-回退.md) — 镜像用 latest 没有版本锚点，官方又不支持降级；只能按 digest 回镜像，或恢复 nexus-data 快照

### 关联与对接（09-对接/）

- [nexus-对接](09-对接/nexus-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 2 个脚本：安装与变更 2 个、检查 0 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [nexus-运维手册](10-运维/nexus-运维手册.md) — 保活巡检与下线评估、blob store 清理、下线前引用面检查

## 缺口

- 无 `06-排障/`：日常操作和排障没有依据

