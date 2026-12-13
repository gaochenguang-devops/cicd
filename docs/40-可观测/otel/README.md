---
title: otel 总览
service: otel
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# otel

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/otel/` 待确认 |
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

### 配置说明（config/）

- [OpenTelemetry-Sidecar接入](config/OpenTelemetry-Sidecar接入.md) — 改造前的链路是：

### 设计文档（design/）

- [OpenTelemetry可观测性](design/OpenTelemetry可观测性.md) — 一个具体对比：改造前想知道"哪个 Pod 占内存最多"，只能 kubectl top pod 看当下快照，看不了趋势；改造后一条 PromQL …
- [OpenTelemetry微服务实战](design/OpenTelemetry微服务实战.md) — 前面两项已经装好了后端（Jaeger 存 trace、Collector 收数据），但一直在用 curl 手工往 4318 灌假 span 来验…

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径
- 无 `runbook/`：日常操作和排障没有依据

