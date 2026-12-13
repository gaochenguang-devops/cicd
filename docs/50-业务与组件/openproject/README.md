---
title: openproject 总览
service: openproject
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# openproject

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/openproject/` 待确认 |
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

### 安装部署（install/）

- [OpenProject部署与集成](install/OpenProject部署与集成.md) — 最后更新：2026-12-01

### 回退方案（rollback/）

- [OpenProject-回退](rollback/OpenProject-回退.md) — Rails migration 单向，回退=恢复 pg_dump + assets + 同一镜像 tag，三个业务组件必须同版本

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

