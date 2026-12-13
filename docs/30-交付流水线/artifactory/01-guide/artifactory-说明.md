---
title: Artifactory 是什么
service: artifactory
type: guide
env: [dev, test, prod]
version: 7.104.7
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/artifactory/
---

# Artifactory 是什么

## 1. 一句话

**构建产物仓库**：Jenkins 每次构建出来的 jar、包、制品，归档到这里，按版本留档，需要时能按版本取回来。

和 Nexus 的分工要说清，否则两个仓库会互相打架：

| 仓库 | 干什么 | 典型内容 |
|---|---|---|
| **Nexus** | Maven **依赖代理**（拉别人的包） | `spring-boot`、`junit` 等第三方 jar |
| **Artifactory** | 自家**产物归档**（存自己的包） | `maven-demo-1.0.9.jar`、构建产物 |

**一句话记住**：Nexus 是「进料口」，Artifactory 是「成品库」。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 每个版本的 jar 都留档（37+ 版本） | 不做镜像存储（那是 Harbor） |
| 按版本/构建号精确取回 | 不做 CI 构建（那是 Jenkins） |
| 构建产物与代码版本对应 | 不做通用 Git LFS 大文件（有但这儿不用） |
| 依赖代理加速（也可当 Maven 仓库用） | 不做高可用（单副本） |

## 3. 在你这套环境里长什么样

```
Jenkins 构建完成
   │ curl -T target/maven-demo.jar
   ▼
artifactory.corp.local（ns artifactory，7.104.7）
   ├── artifactory（主服务，PVC 20Gi）
   └── artifactory-db（PostgreSQL 16，PVC 5Gi）
   │
   ▼
libs-release-local/  ← 存放 build-artifacts
```

| 项 | 值 |
|---|---|
| 版本 | `artifactory-oss:7.104.7`（开源版） |
| 命名空间 | `artifactory` |
| 入口 | `https://artifactory.corp.local` |
| 管理员 | `admin` / `.env` 的 `ARTIFACTORY_ADMIN_PASS` |
| 存储 | PVC `artifactory-data` 20Gi（`local-arti-data`）、`artifactory-pg` 5Gi |
| 主要仓库 | `build-artifacts`（本地仓库，已 37 个版本） |

## 4. 必须知道的 4 个概念

**Repository（仓库）**：Artifactory 里的一级分类。三种类型：`local`（自己存）、`remote`（代理外部）、`virtual`（聚合前两者）。

**Artifact（制品）**：仓库里的一个文件，用 `group/artifact/version/file` 定位（Maven 布局）。

**Build Info（构建信息）**：把「这次构建产出哪些制品、用哪些依赖」记成一条记录，可以按构建号查。本环境**没启用**，只有裸文件。

**AQL（Artifactory Query Language）**：查制品的语法，比 REST 灵活。日常用得少，批量清理时有用。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Jenkins | 唯一写入方（上传制品） |
| Nexus | 互补：Nexus 拉依赖，Artifactory 存产物 |
| Harbor | 分工：Harbor 存镜像，Artifactory 存 jar |
| gateway | 入口 |
| cert-manager | TLS |
| backup | PG dump + `artifactory-data` 卷 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| Web UI | `https://artifactory.corp.local` |
| 仓库浏览 | `https://artifactory.corp.local/ui/repos/tree/General/build-artifacts` |
| 直接下载 | `https://artifactory.corp.local/artifactory/build-artifacts/<group>/<artifact>/<version>/<file>.jar` |
| API | `https://artifactory.corp.local/artifactory/api/...`（Basic Auth） |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| UI 502 / 打不开 | `artifactory` Pod 挂了，或 PG 没连上 |
| 上传 401 / 403 | 凭据错 / 仓库权限不够 |
| 上传 413 | nginx 的 `client_max_body_size` 太小 |
| 磁盘满 | 20Gi 卷满，需清理旧版本 |
| 启动很慢（>3 分钟） | OSS 版首次启动要初始化 DB，正常；超过 10 分钟看日志 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 上传、下载、清理制品 | [`03-usage/artifactory-使用手册.md`](../03-usage/artifactory-使用手册.md) |
| 日常使用细节（含 curl 示例） | [`06-runbook/JFrog制品库使用手册.md`](../06-runbook/JFrog制品库使用手册.md) |
| 和 Sonar 一起部署的过程 | [`../../30-交付流水线/sonarqube/02-install/Sonar与Artifactory.md`](../../../30-交付流水线/sonarqube/02-install/Sonar与Artifactory.md) |
