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
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 定义全栈备份范围与恢复演练，本身不是部署对象 |

## 文档索引

### 设计文档（design/）

- [全栈备份与恢复方案](design/全栈备份与恢复方案.md) — 实测（2026-12-12）：

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径
- 无 `runbook/`：日常操作和排障没有依据

