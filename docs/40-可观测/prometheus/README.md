---
title: prometheus 总览
service: prometheus
type: design
env: [all]
version: 2.55.1
status: active
owner: 高晨光
updated: 2026-12-13
---

# prometheus

入口：`https://prometheus.corp.local`　｜　命名空间：`monitoring`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v2.55.1 |
| 部署清单 | `manifests/monitoring/` |
| 依赖 | kube-state-metrics 2.14.0、node-exporter、blackbox-exporter 0.25.0、Thanos sidecar |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | Deployment `Recreate`，数据在宿主机 `/data/monitoring/prometheus`，保留 3d |

## 文档索引

### 使用与排障（runbook/）

- [TargetDown排查手册](runbook/TargetDown排查手册.md) — kubectl get pods -A -o json | python3 -c '

### 配置说明（config/）

- [告警规则体系](config/告警规则体系.md) — 写规则最容易犯的错不是写错表达式，而是写了一堆永远不会触发的规则。所以这次重建按三条硬约束来：

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径

