---
title: alertmanager 总览
service: alertmanager
type: design
env: [all]
version: 0.27.0
status: active
owner: Morning
updated: 2026-12-14
---

# alertmanager

入口：`https://alertmanager.corp.local`　｜　命名空间：`monitoring`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v0.27.0 |
| 部署清单 | `manifests/monitoring/` |
| 依赖 | Prometheus（规则来源）、`dingtalk-bridge`、`es-alerts`（通知出口） |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 单副本无 PVC，silences 随 Pod 重建丢失 |

## 文档索引

### 说明（01-说明/）

- [alertmanager-说明](01-说明/alertmanager-说明.md) — 分组/抑制/静默，以及告警反复触发的两个源头

### 使用（03-使用/）

- [alertmanager-使用手册](03-使用/alertmanager-使用手册.md) — 看告警详情、静默、治反复 firing、彻底删告警

### 安装部署（02-安装/）

- [告警接入](02-安装/告警接入.md) — 指标采集                   规则判定                     路由/抑制                AI …

### 配置说明（07-配置/）

- [企业微信告警接入教程](07-配置/企业微信告警接入教程.md) — 目标：让 Alertmanager 的 critical 告警同时进企业微信群和钉钉群，warning 仍只进钉钉。全程复用集群里已经在跑的 w…
- [AI告警研判](07-配置/AI告警研判.md) — 用本机 Ollama 上的大模型给 Alertmanager 告警和现场日志做结构化研判：告警进来先看是不是噪声、紧急度多高、下一步查什么；日志…

### 回退方案（05-回退/）

- [Alertmanager-回退](05-回退/Alertmanager-回退.md) — 全栈最容易回退的组件：无状态、秒切镜像；代价是 silences 丢失需手工重建

### 关联与对接（09-对接/）

- [alertmanager-对接](09-对接/alertmanager-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 3 个脚本：安装与变更 2 个、检查 1 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [alertmanager-运维手册](10-运维/alertmanager-运维手册.md) — Watchdog 常驻含义、路由与静默、通知通道验证

## 缺口

- 无 `06-排障/`：日常操作和排障没有依据

