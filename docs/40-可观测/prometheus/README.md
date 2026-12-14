---
title: prometheus 总览
service: prometheus
type: design
env: [all]
version: 2.55.1
status: active
owner: Morning
updated: 2026-12-14
---

# prometheus

入口：`https://prometheus.corp.local`　｜　命名空间：`monitoring`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v2.55.1 |
| 部署清单 | `manifests/monitoring/` |
| 依赖 | kube-state-metrics 2.14.0、node-exporter、blackbox-exporter 0.25.0、Thanos sidecar |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | Deployment `Recreate`，数据在宿主机 `/data/monitoring/prometheus`，保留 3d |

## 文档索引

### 说明（01-说明/）

- [prometheus-说明](01-说明/prometheus-说明.md) — 指标采集 + 告警判定，3 天本地保留

### 使用（03-使用/）

- [prometheus-使用手册](03-使用/prometheus-使用手册.md) — 查指标、加 target、无损 reload、改告警规则

### 使用与排障（06-排障/）

- [TargetDown排查手册](06-排障/TargetDown排查手册.md) — kubectl get pods -A -o json | python3 -c '

### 配置说明（07-配置/）

- [告警规则体系](07-配置/告警规则体系.md) — 写规则最容易犯的错不是写错表达式，而是写了一堆永远不会触发的规则。所以这次重建按三条硬约束来：

### 关联与对接（09-对接/）

- [prometheus-对接](09-对接/prometheus-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 2 个脚本：安装与变更 1 个、检查 1 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [prometheus-运维手册](10-运维/prometheus-运维手册.md) — target 掉线排查、规则热加载、序列基数与 retention

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径

