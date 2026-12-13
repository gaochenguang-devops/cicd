---
title: security 总览
service: security
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# security

入口：`—（无独立入口）`　｜　命名空间：`跨 `gateway`/`harbor`/`cert-manager`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 方案类；落地组件见各产品 |
| 部署清单 | `manifests/gateway/`、`manifests/harbor/` |
| 依赖 | cert-manager、Harbor Trivy、gateway Basic Auth |
| 备份覆盖 | 见 `10-平台基础/backup/08-design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 覆盖入口/身份/镜像/运行时/数据五层，本身无部署对象 |

## 文档索引

### 说明（01-guide/）

- [security-说明](01-guide/security-说明.md) — 六层防护面、凭据治理、扫描与审计的覆盖范围

### 使用（03-usage/）

- [security-使用手册](03-usage/security-使用手册.md) — 查凭据泄露、跑扫描、做基线核查

### 设计文档（08-design/）

- [凭据与泄露审计](08-design/凭据与泄露审计.md) — 第一轮按「已知真值做字符串包含」扫描时，有几处因为转义或编码形态没被匹配到，第二轮改用通用正则 + 逐条人工判定后全部修掉：
- [全域安全防护方案](08-design/全域安全防护方案.md) — 一条原则贯穿全文：安全不是加设备，是减少「能碰到东西的路径」。这套环境现在的问题几乎全在这一点上——不是缺 WAF、缺堡垒机，而是同一个服务同时…

### 关联与对接（09-interop/）

- [security-对接](09-interop/security-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

## 缺口

- 无 `02-install/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `rollback/`：出问题没有回退路径
- 无 `runbook/`：日常操作和排障没有依据

