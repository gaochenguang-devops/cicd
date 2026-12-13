---
title: Rancher 是什么
service: rancher
type: guide
env: [dev, test, prod]
version: 2.13.3
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/rancher/
---

# Rancher 是什么

## 1. 一句话

**K8s 的图形化管理台**：kubectl 能干的它都能点着干（看 Pod、查日志、进容器、改副本、装 Helm chart），而且有中文界面。

它**不是必需的**——集群没有它照样跑。它的价值是「不用记命令也能定位问题」。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 图形化看所有 namespace 的资源 | 不做 CI（那是 Jenkins） |
| 点一下看 Pod 日志 / 进 shell | 不做 GitOps（那是 ArgoCD） |
| 图形化装 Helm chart | 不做监控（内置的那套没启用） |
| 多集群统一管理（本环境单集群） | 不做存储（那是 Longhorn） |

**和 kubectl 的关系**：等价，不是替代。**排障时命令行更快，看全局时 Rancher 更直观。**

## 3. 在你这套环境里长什么样

```
浏览器 → rancher.corp.local
   ▼
Rancher 2.13.3（ns cattle-system）
   ├── rancher（主服务，Deployment）
   ├── rancher-webhook（准入校验）
   └── 内置 SQLite/etcd 存状态（用 Helm 的 PVC 或本地）
   ▼
管理本地集群（local，就是它跑在自己上面）
```

| 项 | 值 |
|---|---|
| 版本 | `rancher/rancher:v2.13.3` + `rancher-webhook:v0.9.3` |
| 命名空间 | `cattle-system` |
| 入口 | `https://rancher.corp.local` |
| 管理员 | `admin` / `.env` 的 `RANCHER_ADMIN_PASS` |
| Helm chart | `rancher-2.13.3`（rev 见 `helm -n cattle-system list`） |
| 界面语言 | 中文（已汉化） |

## 4. 必须知道的 4 个概念

**Cluster（集群）**：Rancher 管理的第一层。本环境只有一个叫 `local` 的集群——**就是它自己所在的那个**。

**Project（项目）**：Rancher 在 K8s namespace 之上加的一层分组，用来做 RBAC。**它不是 K8s 原生概念**，删它不影响 namespace。

**`local` 集群的特殊性**：它是 Rancher 自己所在集群，**不能删**。所有 `cattle-*` 命名空间都是它自己的。

**`rancher-webhook` 的作用**：准入控制器。**它挂了之后所有资源创建都会被拒**（因为 webhook 不可达），表现为「什么都创建不了」——这是 Rancher 最典型的故障。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| K8s（local 集群） | 管理对象 |
| Helm | 安装方式 + 升级通道 |
| Longhorn | 可选的存储驱动集成 |
| ArgoCD | 分工：Rancher 是「手动点」，ArgoCD 是「Git 驱动」 |
| gateway | 入口 |
| backup | etcd 快照 / Rancher 的 `management.cattle.io` 资源 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| 登录 | `https://rancher.corp.local` |
| 集群总览 | `/dashboard/home` |
| 某集群的资源 | `/dashboard/c/local/...` |
| 工作负载 | `/dashboard/c/local/explorer/workload` |
| 应用市场（Helm） | `/dashboard/c/local/apps/charts` |
| 用户与权限 | `/dashboard/c/local/security/users` |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 页面 502 / 打不开 | `rancher` Pod 状态；`rancher-webhook` 是否在 |
| 能登录但看不到集群 | `cattle-cluster-agent` 连不上 |
| 「创建资源失败」且无具体错 | `rancher-webhook` 挂了（准入拒绝） |
| 一直转圈 | 后端连不上 K8s API |
| 登录报 `Unauthorized` | 密码错 / 账号被锁 |
| 中文没生效 | 浏览器语言设置（Rancher 按 `Accept-Language` 自动选） |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么用 Rancher 看日志、进容器、装 chart | [`03-usage/rancher-使用手册.md`](../03-usage/rancher-使用手册.md) |
| 详细图文操作手册 | [`06-runbook/Rancher使用手册.md`](../06-runbook/Rancher使用手册.md) |
| 部署与汉化 | [`02-install/Rancher部署与汉化.md`](../02-install/Rancher部署与汉化.md) |
| 升级（不支持降级） | [`04-upgrade/Rancher-2.13.x升级.md`](../04-upgrade/Rancher-2.13.x升级.md) |
| 回退（只能 etcd 快照） | [`05-rollback/Rancher-回退.md`](../05-rollback/Rancher-回退.md) |
