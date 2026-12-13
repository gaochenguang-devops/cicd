---
title: prometheus 总览
service: prometheus
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# prometheus

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/prometheus/` 待确认 |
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

- [TargetDown排查手册](runbook/TargetDown排查手册.md) — kubectl get pods -A -o json | python3 -c '

### 配置说明（config/）

- [告警规则体系](config/告警规则体系.md) — 写规则最容易犯的错不是写错表达式，而是写了一堆永远不会触发的规则。所以这次重建按三条硬约束来：

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径

