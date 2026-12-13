---
title: backup 总览
service: backup
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# backup

入口：`—（无对外入口）`　｜　命名空间：`—（集群级）`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 方案类，无独立组件 |
| 部署清单 | `scripts/backup/` |
| 依赖 | MinIO（S3 兼容）、宿主机 `/backup`（sde，95G） |
| 备份覆盖 | 见 `10-平台基础/backup/08-design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 定义全栈备份范围与恢复演练，本身不是部署对象 |

## 文档索引

### 说明（01-guide/）

- [backup-说明](01-guide/backup-说明.md) — 备份范围、RPO/RTO 口径、四层备份与恢复的先后顺序

### 使用（03-usage/）

- [backup-使用手册](03-usage/backup-使用手册.md) — 每天怎么备、按对象怎么恢复、恢复后怎么验证

### 设计文档（08-design/）

- [全栈备份与恢复方案](08-design/全栈备份与恢复方案.md) — 实测（2026-12-12）：

### 关联与对接（09-interop/）

- [backup-对接](09-interop/backup-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

## 缺口

- 无 `02-install/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `rollback/`：出问题没有回退路径
- 无 `runbook/`：日常操作和排障没有依据

