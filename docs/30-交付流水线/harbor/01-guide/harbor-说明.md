---
title: Harbor 是什么
service: harbor
type: guide
env: [dev, test, prod]
version: 2.15.4
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/harbor/
---

# Harbor 是什么

## 1. 一句话

**公司内部的镜像仓库**：所有容器镜像都存这里，Jenkins 构建完推上来，K8s 部署时从这里拉，同时它用 Trivy 给每个镜像做漏洞扫描。

它替代了 Docker Hub——集群里几乎每个 Pod 的镜像都来自 `harbor.corp.local`。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 私有镜像集中存储（不用连外网） | 不构建镜像（构建在 Jenkins） |
| 镜像漏洞扫描（Trivy） | 不做运行时防护（扫的是静态层） |
| 基于项目的访问控制（RBAC） | 不做镜像签名（未启用 Notary） |
| 镜像复制、保留策略 | 不做跨集群同步（单实例） |
| 制品（Chart/文件）存储 | 不做通用制品库（那个是 Artifactory/Nexus） |

## 3. 在你这套环境里长什么样

```
Jenkins（构建）
   │ docker build + push
   ▼
harbor.corp.local（ns harbor，v2.15.4）
   ├── core（API/UI，Deployment）
   ├── registry（存镜像层，PVC 30Gi）
   ├── jobservice（扫描/复制任务）
   ├── portal（前端）
   ├── nginx（反向代理）
   ├── db（PostgreSQL，PVC 5Gi）
   ├── redis（缓存，PVC 2Gi）
   └── trivy（扫描器，PVC 5Gi）
   │
   ▼
K8s 拉镜像（imagePullSecrets: harbor-regcred）
```

| 项 | 值 |
|---|---|
| 版本 | `goharbor/*:v2.15.4`（chart `harbor-1.19.4`） |
| 命名空间 | `harbor` |
| 入口 | `https://harbor.corp.local` |
| 管理员 | `admin` / `.env` 的 `HARBOR_ADMIN_PASS` |
| 项目 | `apps`（业务镜像）、`library`（基础镜像转存） |
| 漏洞扫描 | Trivy，推送时自动触发 |
| 存储 | registry 30Gi、db 5Gi、redis 2Gi、trivy 5Gi、joblog 2Gi（全部 `local` StorageClass） |

**一个必须知道的变化**：早期通过 NodePort `30090` 访问，现在 **NodePort 已全部关闭**，只能走域名 `harbor.corp.local`。`.env` 里的 `HARBOR_REGISTRY=192.168.200.12:30090` 是**失效配置**，新脚本不要再用。

## 4. 必须知道的 4 个概念

**Project（项目）**：镜像的命名空间。`apps/maven-demo:1.0.9` 里 `apps` 是项目、`maven-demo` 是仓库、`1.0.9` 是 tag。

**Robot Account（机器人账号）**：给流水线用的、权限受限的账号。比用 admin 安全，且能按项目授权。

**Trivy 扫描**：推镜像后自动扫，结果分 `Critical/High/Medium/Low`。流水线里 `Critical > 0` 直接失败。

**retention（保留策略）**：按 tag 数量或天数自动清理旧镜像。不配的话 30Gi 很快满。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Jenkins | 推送方；robot 账号 + Harbor API 轮询扫描结果 |
| ArgoCD / K8s | 拉取方；节点需要 `harbor-regcred` 或项目允许匿名拉 |
| Trivy | 内置组件，扫不到就是安全门禁失效 |
| gateway | 入口 |
| cert-manager | 若走 https，证书要匹配 `harbor.corp.local` |
| backup | `harbor-database` 的 PG dump + registry 卷快照 |

## 6. 从哪进去

`https://harbor.corp.local` → `admin` / `.env` 的 `HARBOR_ADMIN_PASS`。

命令行登录（推送前必须）：

```bash
docker login harbor.corp.local -u admin
# 或用 robot：docker login harbor.corp.local -u robot\$jenkins -p <token>
```

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| `docker push` 报 `unauthorized` | 没登录 / robot 权限不够 / 项目不存在 |
| push 报 `x509: certificate signed by unknown authority` | 节点没信任自签证书，需配 `insecure-registries` 或装 CA |
| Pod `ImagePullBackOff` | 镜像不存在 / `imagePullSecret` 没配 / 项目是私有的 |
| 扫描一直 `Pending` | trivy Pod 挂了或资源不足 |
| 磁盘满、push 失败 | registry 卷 30Gi 满了，配 retention 清理 |
| 502 / 打不开 | core 或 nginx Pod 挂了 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 推镜像、建项目、看扫描结果 | [`03-usage/harbor-使用手册.md`](../03-usage/harbor-使用手册.md) |
| 镜像与制品怎么流转 | [`08-design/镜像与制品拉取.md`](../08-design/镜像与制品拉取.md) |
| 镜像和制品怎么被拉取 | [`08-design/镜像与制品拉取.md`](../08-design/镜像与制品拉取.md) |
| 漏洞门禁怎么接进流水线 | [`../../30-交付流水线/jenkins/08-design/流水线安全与构建监控.md`](../../../30-交付流水线/jenkins/08-design/流水线安全与构建监控.md) |
