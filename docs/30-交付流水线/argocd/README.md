---
title: argocd 总览
service: argocd
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# argocd

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/argocd/` 待确认 |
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

- [ArgoCD-Helm部署](install/ArgoCD-Helm部署.md) — 本环境其实有两条并行的部署链路，先分清楚，否则容易改错地方：

### 版本升级（upgrade/）

- [ArgoCD-版本升级](upgrade/ArgoCD-3.6.6升级.md) — ArgoCD 的 ApplicationSets 界面在 v3.5.0 引入，标注为 alpha。官方给出的能力清单只有四项：

### 配置说明（config/）

- [ArgoCD忽略字段与HPA](config/ArgoCD忽略字段与HPA.md) — 在 Application 上加两段，缺一不可：

### 设计文档（design/）

- [GitOps与ArgoCD](design/GitOps与ArgoCD.md) — 顺带纠正一个常见误判："镜像没建好 ArgoCD 就同步了"在这条链路上不会发生。旧顺序是 build → push → 写清单，清单落地时镜像…

### 回退方案（rollback/）

- [ArgoCD-回退](rollback/ArgoCD-回退.md) — 原生 manifest 部署，没有 helm rollback；三条路：rollout undo、固定旧镜像、git revert。重点写清 CRD 不回退、selfHeal 会覆盖回退结果

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

