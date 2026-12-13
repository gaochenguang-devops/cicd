---
title: harbor 总览
service: harbor
type: design
env: [all]
version: 2.15.4
status: active
owner: 高晨光
updated: 2026-12-13
---

# harbor

入口：`https://harbor.corp.local`　｜　命名空间：`harbor`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v2.15.4（chart `harbor-1.19.4`） |
| 部署清单 | `manifests/harbor/` |
| 依赖 | 内置 PostgreSQL、Valkey、Trivy（均为 StatefulSet）；PVC `harbor-registry-pvc` 30Gi |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 全栈镜像单一来源，Trivy 漏扫开启；`30090` NodePort 已停用，统一走域名 |

## 文档索引

### 设计文档（design/）

- [镜像与制品拉取](design/镜像与制品拉取.md) — 流水线一次成功构建会把同一个交付物放到三个地方，拉取方式完全不同：

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径
- 无 `runbook/`：日常操作和排障没有依据

