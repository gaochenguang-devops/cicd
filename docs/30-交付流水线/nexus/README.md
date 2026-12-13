---
title: nexus 总览
service: nexus
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# nexus

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/nexus/` 待确认 |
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

- [Nexus制品仓库](install/Nexus制品仓库.md) — 清单与脚本：manifests/nexus/00-base.yaml、manifests/nexus/10-deploy.yaml、script…

### 回退方案（rollback/）

- [Nexus-回退](rollback/Nexus-回退.md) — 镜像用 latest 没有版本锚点，官方又不支持降级；只能按 digest 回镜像，或恢复 nexus-data 快照

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

