---
title: jaeger 总览
service: jaeger
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# jaeger

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/jaeger/` 待确认 |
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

- [Jaeger分布式追踪](install/Jaeger分布式追踪.md) — 前面已经把这套环境的指标（Prometheus + Grafana + Thanos）和日志（Loki + OTel Collector）都拉起…

### 回退方案（rollback/）

- [Jaeger-回退](rollback/Jaeger-回退.md) — badger 内嵌存储无快照机制：同版本保留卷、跨版本换空卷；含 LOCK 文件残留的处理

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

