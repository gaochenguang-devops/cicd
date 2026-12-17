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
- [告警研判服务-使用](03-使用/告警研判服务-使用.md) — 健康检查、启停（Linux systemd / 裸机脚本 / 手写命令 + Windows）、数据源体检、自测、真实注入、看结论、反馈、审批、排障、回滚（傻瓜式，逐条带期望输出）

### 安装部署（02-安装/）

- [告警接入](02-安装/告警接入.md) — 指标采集                   规则判定                     路由/抑制                AI …

### 配置说明（07-配置/）

- [告警研判服务](07-配置/告警研判服务.md) — **当前在用**：FastAPI 分层工程（`apps/alert-triage`），指纹去重 + 10 条硬规则 + 五路取证 + RAG + 模型研判四道护栏 + 分级推送；含 Skill（SKILL.md + tools.json）规范、skill 安装与知识导入
- [AI告警研判](07-配置/AI告警研判.md) — ~~历史设计~~：服务器 systemd `aiops-gateway`，模型单点，2026-12-12 起已停用；配置与排障以《告警研判服务》为准

### 设计（08-设计/）

- [告警研判服务-实现原理](08-设计/告警研判服务-实现原理.md) — 四条不变量、端到端时序、指纹算法、Redis 降噪状态机、规则引擎与 `_fmt`、五路取证裁剪、RAG 切片与混合检索、Skill 渐进披露、LLM 调用与四道护栏、融合公式、抑制三重门槛、持久化与降级矩阵、性能预算

### 回退方案（05-回退/）

- [Alertmanager-回退](05-回退/Alertmanager-回退.md) — 全栈最容易回退的组件：无状态、秒切镜像；代价是 silences 丢失需手工重建

### 关联与对接（09-对接/）

- [alertmanager-对接](09-对接/alertmanager-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 3 个脚本：安装与变更 2 个、检查 1 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [alertmanager-运维手册](10-运维/alertmanager-运维手册.md) — 路由与静默、通知通道验证、`Watchdog` 心跳已于 2026-12-14 删除的说明

## 缺口

- 无 `06-排障/`：日常操作和排障没有依据

