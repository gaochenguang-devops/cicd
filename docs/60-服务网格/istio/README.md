---
title: istio 总览
service: istio
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# istio

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/istio/` 待确认 |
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

- [Istio服务网格](install/Istio服务网格.md) — 单节点 K8s 上的 Istio 1.31.5 落地记录：控制面/数据面怎么装、maven-demo 怎么接进来、mTLS 怎么真正变成"强制"…

### 使用与排障（runbook/）

- [Istio服务网格手册](runbook/Istio服务网格手册.md) — 如果你只有 10 分钟，按这个顺序看：1.2 控制面与数据面 → 1.4 流量怎么被劫持 → 2.2 版本选择的硬约束 → 3.2 第一个路由。
- [Kiali服务网格UI](runbook/Kiali服务网格UI.md) — !Kiali 概述页

### 配置说明（config/）

- [注入范围治理](config/注入范围治理.md) — 这就是最危险的地方：注入只在新 Pod 创建时生效。剩下 99 个 Pod 是打标签之前建的，现在一切正常；但每重启一次就悄悄多一层 sidec…

### 回退方案（rollback/）

- [Istio-回退](rollback/Istio-回退.md) — 控制面可回、数据面允许差一个 minor；跨大版本必须逐版本退，CRD 不回退

## 缺口


