---
title: Nexus 是什么
service: nexus
type: guide
env: [dev, test, prod]
version: 3.7x
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/nexus/
---

# Nexus 是什么

## 1. 一句话

**Maven 依赖的本地缓存与代理**：第一次构建从公网拉 `spring-boot`，之后所有构建都从 Nexus 拿，不再出网。

它解决的是**构建速度**和**外网依赖**两件事。没有它，每次 `mvn package` 都要等公网、而且断网就构不出包。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| Maven 依赖缓存（第二次构建从秒级降到 0） | 不做自家产物归档（那是 Artifactory） |
| 内网构建不依赖外网 | 不做镜像仓库（那是 Harbor） |
| 统一依赖版本（防止各人拉到不同版本） | 不做 CI（那是 Jenkins） |
| 私服部署（`mvn deploy`） | 不做高可用（单副本） |

**和 Artifactory 的边界**：Nexus 存「别人的包」，Artifactory 存「自己的包」。见 [`../../30-交付流水线/artifactory/01-guide/artifactory-说明.md`](../../artifactory/01-guide/artifactory-说明.md)。

## 3. 在你这套环境里长什么样

```
Jenkins agent（mvn package）
   │ settings.xml: <mirrorOf>*</mirrorOf> → nexus.corp.local
   ▼
Nexus（ns nexus，nexus3:latest，PVC 10Gi）
   ├── maven-central（proxy → repo1.maven.org）
   ├── maven-public（group，聚合上面）
   └── maven-releases / maven-snapshots（hosted，自家包）
```

| 项 | 值 |
|---|---|
| 版本 | `nexus3:latest`（**没用固定 tag，这是隐患**） |
| 命名空间 | `nexus` |
| 入口 | `https://nexus.corp.local` |
| 管理员 | `admin` / `.env` 的 `NEXUS_ADMIN_PASS`（初始密码在 `/nexus-data/admin.password`） |
| 存储 | PVC `nexus-data` 10Gi（`local-nexus`，hostPath） |
| 默认端口 | 8081 |

## 4. 必须知道的 4 个概念

**Repository（仓库）**：三种。
- `proxy`：代理外部（`maven-central`），第一次访问才去拉，然后缓存
- `hosted`：自己存（`maven-releases`）
- `group`：把多个合成一个入口（`maven-public`）

**Blob Store（存储）**：真正放文件的地方。Nexus 3 默认一个 `default` blob store，在 `/nexus-data/blobs/default`。

**`settings.xml` 的 mirror**：`<mirrorOf>*</mirrorOf>` 表示「所有仓库请求都走 Nexus」。这是让构建不出网的关键一行。

**Cleanup Policy**：定期清缓存。没有它，10Gi 会被 Maven 的依赖塞满（实测量：一次全量 Spring Boot 构建约 300MB）。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Jenkins | 唯一消费者（`mvn` 构建） |
| 公网 Maven Central | 上游代理源 |
| Artifactory | 互补，别混用同一个 |
| gateway | 入口 |
| backup | `nexus-data` 卷必须备份（含 blob） |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| Web UI | `https://nexus.corp.local` |
| Maven 仓库地址 | `https://nexus.corp.local/repository/maven-public/` |
| Browse | `https://nexus.corp.local/#browse/browse:maven-central` |

**登录**：`admin` + `.env` 的 `NEXUS_ADMIN_PASS`。若 `.env` 没有，去 Pod 里读初始密码：

```bash
kubectl -n nexus exec deploy/nexus -- cat /nexus-data/admin.password
```

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| `mvn` 卡在 `Downloading` | Nexus 在回源公网，慢或断网 |
| `Could not resolve dependencies` | 依赖不在 Nexus 里且回源失败 |
| UI 打不开但 Pod Running | 启动中（Nexus 启动要 1~2 分钟） |
| 磁盘满 | 缓存没清，看 `blobs/default` 大小 |
| `401` 拉私有包 | `settings.xml` 的 server 凭据缺失 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么配 mirror、怎么清缓存 | [`03-usage/nexus-使用手册.md`](../03-usage/nexus-使用手册.md) |
| 部署过程 | [`02-install/Nexus制品仓库.md`](../02-install/Nexus制品仓库.md) |
| 回退（卷与 blob 怎么保） | [`05-rollback/Nexus-回退.md`](../05-rollback/Nexus-回退.md) |
| 凭据怎么配 | [`07-config/CI凭据治理.md`](../../jenkins/07-config/CI凭据治理.md) |
