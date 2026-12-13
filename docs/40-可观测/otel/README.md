---
title: otel 总览
service: otel
type: design
env: [all]
version: 2.23.0
status: active
owner: 高晨光
updated: 2026-12-13
---

# otel

入口：`—（无 UI，数据进 Jaeger）`　｜　命名空间：`otel-sidecar`、`otel-demo`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | Collector 随 Jaeger 2.23.0；otel-demo 1.0.0/1.0.1 |
| 部署清单 | `manifests/otel-sidecar/` |
| 依赖 | Jaeger（:4317 OTLP）、Prometheus |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | DaemonSet sidecar 模式 + `otel-demo` 三服务；Loki/Tempo 已停用 |

## 文档索引

### 配置说明（config/）

- [OpenTelemetry-Sidecar接入](config/OpenTelemetry-Sidecar接入.md) — 改造前的链路是：

### 设计文档（design/）

- [OpenTelemetry可观测性](design/OpenTelemetry可观测性.md) — 一个具体对比：改造前想知道"哪个 Pod 占内存最多"，只能 kubectl top pod 看当下快照，看不了趋势；改造后一条 PromQL …
- [OpenTelemetry微服务实战](design/OpenTelemetry微服务实战.md) — 前面两项已经装好了后端（Jaeger 存 trace、Collector 收数据），但一直在用 curl 手工往 4318 灌假 span 来验…

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径
- 无 `runbook/`：日常操作和排障没有依据

