---
title: otel 总览
service: otel
type: design
env: [all]
version: 2.23.0
status: active
owner: Morning
updated: 2026-12-14
---

# otel

入口：`—（无 UI，数据进 Jaeger）`　｜　命名空间：`otel-sidecar`、`otel-demo`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | Collector 随 Jaeger 2.23.0；otel-demo 1.0.0/1.0.1 |
| 部署清单 | `manifests/otel-sidecar/` |
| 依赖 | Jaeger（:4317 OTLP）、Prometheus |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | DaemonSet sidecar 模式 + `otel-demo` 三服务；Loki/Tempo 已停用 |

## 文档索引

### 说明（01-说明/）

- [otel-说明](01-说明/otel-说明.md) — 采集层：三种信号、sidecar 无代码侵入的原理

### 使用（03-使用/）

- [otel-使用手册](03-使用/otel-使用手册.md) — 接入新服务、四步验证、调采样与 memory_limiter

### 配置说明（07-配置/）

- [OpenTelemetry-Sidecar接入](07-配置/OpenTelemetry-Sidecar接入.md) — 改造前的链路是：

### 设计文档（08-设计/）

- [OpenTelemetry可观测性](08-设计/OpenTelemetry可观测性.md) — 一个具体对比：改造前想知道"哪个 Pod 占内存最多"，只能 kubectl top pod 看当下快照，看不了趋势；改造后一条 PromQL …
- [OpenTelemetry微服务实战](08-设计/OpenTelemetry微服务实战.md) — 前面两项已经装好了后端（Jaeger 存 trace、Collector 收数据），但一直在用 curl 手工往 4318 灌假 span 来验…

### 关联与对接（09-对接/）

- [otel-对接](09-对接/otel-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 3 个脚本：安装与变更 1 个、检查 2 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [otel-运维手册](10-运维/otel-运维手册.md) — pipeline 结构、改配置即重启的影响面、spanmetrics 产出核对

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径
- 无 `06-排障/`：日常操作和排障没有依据

