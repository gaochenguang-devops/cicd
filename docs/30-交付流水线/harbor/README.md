---
title: harbor 总览
service: harbor
type: design
env: [all]
version: 2.15.4
status: active
owner: Morning
updated: 2026-12-15
---

# harbor

入口：`https://harbor.corp.local`　｜　命名空间：`harbor`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v2.15.4（chart `harbor-1.19.4`） |
| 部署清单 | `manifests/harbor/`（`helm/` 为 2026-12-15 从运行中 release 反查还原的 chart 1.19.4 + values + 运行态清单） |
| 依赖 | 内置 PostgreSQL、Valkey、Trivy（均为 StatefulSet）；PVC `harbor-registry-pvc` 30Gi |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 全栈镜像单一来源，Trivy 漏扫开启；`30090` NodePort 已停用，统一走域名 |

## 文档索引

### 说明（01-说明/）

- [harbor-说明](01-说明/harbor-说明.md) — 镜像仓库 + Trivy 扫描、项目/robot 权限模型

### 使用（03-使用/）

- [harbor-使用手册](03-使用/harbor-使用手册.md) — 推镜像、读扫描结果、清空间、配 imagePullSecret

### 设计文档（08-设计/）

- [镜像与制品拉取](08-设计/镜像与制品拉取.md) — 流水线一次成功构建会把同一个交付物放到三个地方，拉取方式完全不同：

### 关联与对接（09-对接/）

- [harbor-对接](09-对接/harbor-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 4 个脚本：安装与变更 2 个、检查 2 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [harbor-运维手册](10-运维/harbor-运维手册.md) — 各组件定位、GC 与项目配额、拉取能力验证、registry 容量
- [helm 部署物](../../../manifests/harbor/helm/README.md) — chart 目录丢失后从 release 反查还原的三件套（values / rendered / tgz），含重建命令与随机 Secret 覆盖步骤

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径
- 无 `06-排障/`：日常操作和排障没有依据

