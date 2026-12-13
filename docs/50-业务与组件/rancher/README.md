---
title: rancher 总览
service: rancher
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# rancher

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/rancher/` 待确认 |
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

- [Rancher部署与汉化](install/Rancher部署与汉化.md) — Rancher 对 K8s 小版本卡得很死，装错大版本会直接不兼容。查支持矩阵后只剩一条线：

### 使用与排障（runbook/）

- [Rancher使用手册](runbook/Rancher使用手册.md) — 浏览器输 https://rancher.corp.local。打不开按这个顺序查：

### 回退方案（rollback/）

- [Rancher-回退](rollback/Rancher-回退.md) — 官方不支持降级；分两档：chart 回退与 etcd 快照恢复（后者会回滚整个集群）

## 缺口


