---
title: istio 总览
service: istio
type: design
env: [all]
version: 1.31.5
status: active
owner: Morning
updated: 2026-12-14
---

# istio

入口：`https://kiali.corp.local`（UI）`　｜　命名空间：`istio-system`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 1.31.5（istiod/pilot + proxyv2）、Kiali 2.36.0 |
| 部署清单 | `manifests/istio/` |
| 依赖 | Prometheus（指标）、Jaeger（链路）、Keycloak（Kiali 登录） |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | `istioctl install` 安装（非 Helm）；全部业务命名空间已注入 sidecar |

## 文档索引

### 说明（01-说明/）

- [istio-说明](01-说明/istio-说明.md) — sidecar/VS/DR/mTLS，以及全量注入带来的 TargetDown 副作用

### 使用（03-使用/）

- [istio-使用手册](03-使用/istio-使用手册.md) — 看拓扑、80/20 灰度、排服务间 503、治 15020 告警

### 安装部署（02-安装/）

- [Istio服务网格](02-安装/Istio服务网格.md) — 单节点 K8s 上的 Istio 1.31.5 落地记录：控制面/数据面怎么装、maven-demo 怎么接进来、mTLS 怎么真正变成"强制"…

### 使用与排障（06-排障/）

- [Istio服务网格手册](06-排障/Istio服务网格手册.md) — 如果你只有 10 分钟，按这个顺序看：1.2 控制面与数据面 → 1.4 流量怎么被劫持 → 2.2 版本选择的硬约束 → 3.2 第一个路由。
- [Kiali服务网格UI](06-排障/Kiali服务网格UI.md) — !Kiali 概述页

### 配置说明（07-配置/）

- [注入范围治理](07-配置/注入范围治理.md) — 这就是最危险的地方：注入只在新 Pod 创建时生效。剩下 99 个 Pod 是打标签之前建的，现在一切正常；但每重启一次就悄悄多一层 sidec…

### 回退方案（05-回退/）

- [Istio-回退](05-回退/Istio-回退.md) — 控制面可回、数据面允许差一个 minor；跨大版本必须逐版本退，CRD 不回退

### 关联与对接（09-对接/）

- [istio-对接](09-对接/istio-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 4 个脚本：安装与变更 3 个、检查 1 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [istio-运维手册](10-运维/istio-运维手册.md) — 注入范围核对、sidecar 证书 24h 与告警阈值、升级顺序

## 缺口


