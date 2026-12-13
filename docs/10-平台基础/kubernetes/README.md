---
title: kubernetes 总览
service: kubernetes
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# kubernetes

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/kubernetes/` 待确认 |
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

- [环境体检与容量基线](runbook/环境体检与容量基线.md) — 单节点集群 pxe-boot-test-1（16C / 36GiB / 64GiB 根盘）的定期体检结论。本文只记录实测数字和判据，不放"应该怎…

### 配置说明（config/）

- [HPA自动扩缩容](config/HPA自动扩缩容.md) — 实测结果：

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径

