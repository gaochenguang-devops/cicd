---
title: argocd 总览
service: argocd
type: design
env: [all]
version: 3.6.6
status: active
owner: Morning
updated: 2026-12-14
---

# argocd

入口：`https://argocd.corp.local`　｜　命名空间：`argocd`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v3.6.6（`quay.io/argoproj/argocd:v3.6.6`） |
| 部署清单 | `manifests/argocd/`、`manifests/argocd-zh/` |
| 依赖 | Keycloak OIDC、GitLab（仓库源）、内置 Redis、dex v2.46.0 |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 7 个 Deployment + 1 个 StatefulSet，原生 manifest 部署（非 Helm） |

## 文档索引

### 说明（01-说明/）

- [argocd-说明](01-说明/argocd-说明.md) — GitOps 同步模型、Application/AppProject、与 Jenkins 的分工

### 使用（03-使用/）

- [argocd-使用手册](03-使用/argocd-使用手册.md) — 同步与回滚、看 OutOfSync、忽略副本数避免与 HPA 冲突

### 安装部署（02-安装/）

- [ArgoCD-Helm部署](02-安装/ArgoCD-Helm部署.md) — 本环境其实有两条并行的部署链路，先分清楚，否则容易改错地方：

### 版本升级（04-升级/）

- [ArgoCD-版本升级](04-升级/ArgoCD-3.6.6升级.md) — ArgoCD 的 ApplicationSets 界面在 v3.5.0 引入，标注为 alpha。官方给出的能力清单只有四项：

### 配置说明（07-配置/）

- [ArgoCD忽略字段与HPA](07-配置/ArgoCD忽略字段与HPA.md) — 在 Application 上加两段，缺一不可：

### 设计文档（08-设计/）

- [GitOps与ArgoCD](08-设计/GitOps与ArgoCD.md) — 顺带纠正一个常见误判："镜像没建好 ArgoCD 就同步了"在这条链路上不会发生。旧顺序是 build → push → 写清单，清单落地时镜像…

### 回退方案（05-回退/）

- [ArgoCD-回退](05-回退/ArgoCD-回退.md) — 原生 manifest 部署，没有 helm rollback；三条路：rollout undo、固定旧镜像、git revert。重点写清 CRD 不回退、selfHeal 会覆盖回退结果

### 关联与对接（09-对接/）

- [argocd-对接](09-对接/argocd-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 3 个脚本：安装与变更 3 个、检查 0 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [argocd-运维手册](10-运维/argocd-运维手册.md) — OutOfSync 处置、HPA 忽略字段、同步与回滚、Fleet 关联

## 缺口

- 无 `06-排障/`：日常操作和排障没有依据

