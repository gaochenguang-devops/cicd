---
title: ArgoCD 是什么
service: argocd
type: guide
env: [dev, test, prod]
version: 3.6.6
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/argocd/
---

# ArgoCD 是什么

## 1. 一句话

**GitOps 部署器**：你把「要部署成什么样」写进 Git 仓库，ArgoCD 盯着这个仓库，发现线上和 Git 不一致就自动（或手动确认后）把线上改成 Git 的样子。

它和 Jenkins 的分工要说清：**Jenkins 负责「造」（构建、测试、推镜像），ArgoCD 负责「摆」（把镜像部署到 K8s）**。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 部署状态可追溯（每次变更对应一个 commit） | 不构建镜像、不跑测试（那是 Jenkins） |
| 线上漂移自动纠正（有人手改 Pod 会被拉回） | 不做灰度/流量切分（那是 Istio / Rollouts） |
| 多环境用同一套清单，只差 values | 不管理非 K8s 资源（数据库账号、DNS 记录） |
| 一键回滚到任一 commit | 不备份数据（回退清单 ≠ 回退数据） |

## 3. 在你这套环境里长什么样

```
GitLab 仓库（gaochenguang-devops/cicd）
   │ deploy/ 分支下的 helm values / 清单
   ▼
ArgoCD（ns argocd，v3.6.6）
   │ 对比 Git 与集群实际状态
   ├── Application: maven-helm-dev   → ns dev-app
   └── Application: maven-helm-test  → ns test-app
   ▼
K8s 集群（kubectl apply 等价动作）
```

| 项 | 值 |
|---|---|
| 版本 | `quay.io/argoproj/argocd:v3.6.6` |
| 命名空间 | `argocd` |
| 组成 | 7 个 Deployment（server / repo-server / applicationset / notifications / redis / dex / zh-proxy）+ 1 个 StatefulSet（application-controller） |
| 部署方式 | 原生 `install.yaml`（**不是 Helm**），中文层是额外加的 nginx 代理 |
| 入口 | `https://argocd.corp.local`（gateway → zh-proxy → argocd-server） |
| 登录 | Keycloak OIDC（`corp` realm）+ 本地 admin 兜底 |
| 受管应用 | `maven-helm-dev`、`maven-helm-test`（均为 Synced/Healthy） |

## 4. 必须知道的 4 个概念

**Application（应用）**：ArgoCD 的核心对象，描述「哪个 Git 路径 → 部署到哪个集群/命名空间」。一个 Application 对应一套部署。

**Sync（同步）**：把 Git 状态应用到集群的动作。`Synced` 表示一致，`OutOfSync` 表示 Git 改了但还没应用（或有人手改了）。

**Health（健康度）**：不是「和 Git 一致」，而是「资源本身是否正常」。`Healthy` 表示 Pod 都起来了；`Degraded` 表示起了但有问题；`Progressing` 表示正在滚。

**Auto-sync / Self-heal**：自动同步开关。开了 auto-sync，Git 一改就部署；开了 self-heal，有人手改会被拉回。**本环境部分应用开了，这会导致「手改两分钟后被还原」的困惑**。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| GitLab | 仓库源；仓库不可达则无法同步（`ComparisonError`） |
| Harbor | 镜像来源；镜像不存在则 Pod `ImagePullBackOff` |
| Jenkins | 上游：Jenkins 构建完把新 tag 写进 values，ArgoCD 再同步 |
| Keycloak | 登录；OIDC 配错则 SSO 用户登不上 |
| gateway | 入口；`argocd.corp.local` |
| backup | 它的状态在 etcd 里，靠 etcd 快照备份；另外 `argocd-cm`/`argocd-rbac-cm` 要单独备份 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| Web UI | `https://argocd.corp.local` |
| CLI | `argocd login argocd.corp.local --username admin --password <见 .env> --grpc-web` |
| 本地 admin | `admin` / `.env` 的 `ARGOCD_ADMIN_PASS`（16 位） |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| Application `OutOfSync` 但点了没反应 | 看 `Sync` 详情的错误，多半是权限或资源冲突 |
| `ComparisonError` | repo-server 连不上 GitLab，或分支/路径写错 |
| 部署成功但 Pod 起不来 | **不是 ArgoCD 的问题**，去看 Pod 的 Events（镜像/PVC/资源） |
| 登录页 404 / 白屏 | zh-proxy 挂了，或 `argocd-server` 的 TLS 配置 |
| 手改配置被还原 | 该应用开了 self-heal，改 Git，不要改集群 |
| ApplicationSet 页没有删除按钮 | **官方 UI 本来就没实现**，用 CLI/kubectl 删 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么同步、回滚、加新应用 | [`03-usage/argocd-使用手册.md`](../03-usage/argocd-使用手册.md) |
| 从零安装、中文层怎么加 | [`02-install/ArgoCD-Helm部署.md`](../02-install/ArgoCD-Helm部署.md) |
| 版本升级的坑（policy.csv 被清空） | [`04-upgrade/ArgoCD-3.6.6升级.md`](../04-upgrade/ArgoCD-3.6.6升级.md) |
| 为什么忽略副本数、避免和 HPA 打架 | [`07-config/ArgoCD忽略字段与HPA.md`](../07-config/ArgoCD忽略字段与HPA.md) |
| GitOps 整体设计 | [`08-design/GitOps与ArgoCD.md`](../08-design/GitOps与ArgoCD.md) |
