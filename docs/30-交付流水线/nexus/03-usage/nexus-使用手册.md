---
title: Nexus 使用手册
service: nexus
type: usage
env: [dev, test, prod]
version: 3.7x
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/nexus/
---

# Nexus 使用手册

> 日常只有三件事：**让构建走 Nexus、看缓存命中、清空间**。

## 1. 开始之前

```bash
kubectl -n nexus get pod                                      # 1/1 Running
curl -sk -o /dev/null -w '%{http_code}\n' https://nexus.corp.local/service/rest/v1/status   # 200
```

**判据**：状态接口返回 200。**启动要等 1~2 分钟**，Pod Running 不代表服务好了。

取管理员密码（若 `.env` 里没有）：

```bash
kubectl -n nexus exec deploy/nexus -- cat /nexus-data/admin.password
```

## 2. 第一次上手：让 `mvn` 走 Nexus（5 分钟）

### 第 1 步：确认 `maven-public` 可用

```bash
curl -sk -o /dev/null -w '%{http_code}\n' \
  https://nexus.corp.local/repository/maven-public/org/springframework/boot/spring-boot/maven-metadata.xml
```

**成功标志**：`200`。第一次访问会慢（Nexus 要去公网拉），**第二次会很快**——这就是缓存生效的证据。

### 第 2 步：配 `settings.xml`

放到 `~/.m2/settings.xml`（Jenkins agent 里是 `/home/jenkins/.m2/settings.xml`）：

```xml
<settings>
  <mirrors>
    <mirror>
      <id>nexus</id>
      <mirrorOf>*</mirrorOf>
      <url>https://nexus.corp.local/repository/maven-public/</url>
    </mirror>
  </mirrors>
  <servers>
    <server>
      <id>nexus-releases</id>
      <username>admin</username>
      <password>${env.NEXUS_ADMIN_PASS}</password>
    </server>
  </servers>
</settings>
```

**`mirrorOf` 写 `*` 的含义**：所有仓库请求都转发到 Nexus，包括 `pom.xml` 里自己声明的。写 `central` 只代理 central，其他仓库还是直连公网——这是最常见的配错。

### 第 3 步：验证构建确实用了 Nexus

```bash
mvn -X dependency:resolve 2>&1 | grep -m5 'nexus.corp.local'
```

**看到什么**：日志里有 `Downloading from nexus: https://nexus.corp.local/repository/maven-public/...`。

**判据**：出现 `nexus.corp.local`。如果还是 `repo.maven.apache.org`，说明 `settings.xml` 没被读到（路径错 / `-s` 没指定）。

### 第 4 步：确认缓存了什么

```bash
curl -sk -u admin:$NEXUS_ADMIN_PASS \
  "https://nexus.corp.local/service/rest/v1/search?repository=maven-central&name=spring-boot" \
  | jq -r '.items[] | "\(.name) \(.version)"' | head
```

**成功标志**：列出刚才拉过的组件。

## 3. 日常任务

### 任务 A：把自家包传到 hosted 仓库

```bash
# 命令行直传（不经过 mvn）
curl -sk -u admin:$NEXUS_ADMIN_PASS --upload-file target/maven-demo-1.0.10.jar \
  "https://nexus.corp.local/repository/maven-releases/com/corp/maven-demo/1.0.10/maven-demo-1.0.10.jar"
```

或在 `pom.xml` 里配 `distributionManagement` + `mvn deploy`。

**注意**：`maven-releases` 默认**禁止覆盖**同版本（返回 400）。要改就改仓库策略 `Deployment policy: Allow redeploy`——但**别改**，覆盖会让版本失去意义。

### 任务 B：看仓库占了多少空间

```bash
kubectl -n nexus exec deploy/nexus -- du -sh /nexus-data/blobs/default
kubectl -n nexus exec deploy/nexus -- du -sh /nexus-data
```

**经验值**：一次完整 Spring Boot 构建约 300MB 缓存；10Gi 大约支撑 30 次不同版本的全新构建。

### 任务 C：清缓存腾空间

**先配 Cleanup Policy**（一次性）：

```bash
curl -sk -u admin:$NEXUS_ADMIN_PASS -X POST \
  "https://nexus.corp.local/service/rest/v1/cleanup-policies" \
  -H 'Content-Type: application/json' \
  -d '{"name":"cache-60d","format":"maven2","notes":"清理 60 天未访问的缓存","criteria":{"lastBlobUpdated":60}}'
```

再把 policy 挂到 `maven-central`：

```bash
curl -sk -u admin:$NEXUS_ADMIN_PASS -X PUT \
  "https://nexus.corp.local/service/rest/v1/repositories/maven/proxy/maven-central" \
  -H 'Content-Type: application/json' \
  -d '{"cleanup":{"policyNames":["cache-60d"]}}'
```

手工跑一次：

```bash
curl -sk -u admin:$NEXUS_ADMIN_PASS -X POST \
  "https://nexus.corp.local/service/rest/v1/repositories/maven-central/cleanup"
```

**成功标志**：`du -sh` 变小。

### 任务 D：加一个新仓库（比如阿里云源）

```bash
curl -sk -u admin:$NEXUS_ADMIN_PASS -X POST \
  "https://nexus.corp.local/service/rest/v1/repositories/maven/proxy" \
  -H 'Content-Type: application/json' \
  -d '{"name":"aliyun","online":true,"storage":{"blobStoreName":"default","strictContentTypeValidation":true},"proxy":{"remoteUrl":"https://maven.aliyun.com/repository/public","contentMaxAge":1440},"maven":{"versionPolicy":"RELEASE","layoutPolicy":"STRICT"}}'
```

然后把它加进 `maven-public` group（UI → `maven-public` → `Member repositories` → 拖进去）。

**为什么要加**：`repo1.maven.org` 在国内不稳定，阿里云源明显更快。

### 任务 E：排查「明明配了 Nexus 还在出网下载」

```bash
# 看 agent 里实际用的 settings
kubectl -n jenkins exec <agent-pod> -- cat /home/jenkins/.m2/settings.xml | grep -A3 mirror
```

| 原因 | 表现 |
|---|---|
| `settings.xml` 路径不对 | 没读到，全出网 |
| `mirrorOf` 写成 `central` | 自声明仓库仍出网 |
| `pom.xml` 里有 `<repositories>` 指向公网且 mirror 没覆盖 | 部分出网 |
| 用了 `-s other-settings.xml` | 覆盖了默认 |

### 任务 F：Nexus 打不开

```bash
kubectl -n nexus logs deploy/nexus --tail=60
kubectl -n nexus exec deploy/nexus -- df -h /nexus-data
```

| 现象 | 原因 | 修法 |
|---|---|---|
| 日志 `Not enough space` | 卷满 | 任务 C 清缓存 |
| 日志 `Cannot lock` / 启动卡住 | 上次非正常退出留了锁 | 删 `/nexus-data/lock` 后重启 |
| Pod Running 但 502 | 还在启动 | 等 2 分钟 |
| `OutOfMemoryError` | 堆太小 | 调 `-Xmx`（默认 2G 够用） |

## 4. 权限与角色

| 角色 | 权限 |
|---|---|
| `nx-admin` | 全部 |
| `nx-developer` | 上传到 hosted |
| `nx-anonymous` | 只读代理仓库（默认开） |

**匿名读**是刻意保留的：不然每个构建都要带凭据。代理仓库只读不写，风险可控。

## 5. 三条红线

1. **不要用 `nexus3:latest` 长期跑**。当前就是这个 tag，意味着节点重启后拉到的可能是新版本，而无提示升级 Nexus 跨大版本会导致 `nexus-data` 格式不兼容、回不去。**建议尽快钉死到 `3.7x.y`。**
2. **不要删 `blobs/default` 目录**。删了等于把仓库配置和文件对不上，UI 里全是「missing blob」错误，只能整个重来。
3. **不要让 `mirrorOf` 写成 `*` 的同时 Nexus 又代理自己**（Nexus 的 `maven-public` 里加了指向自己的 proxy）。会形成循环，请求超时。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| `mvn` 一直 `Downloading` | `curl` 直连 `maven-public` 某个 pom | Nexus 回源慢 / 断网 |
| `Could not resolve` | 看 Nexus UI 的 `Browse → maven-central` | 依赖不在 central |
| 上传 400 | 看响应体 `Repository does not allow updating assets` | releases 覆盖被拒（正常） |
| 缓存没生效 | `mvn -X \| grep nexus` | `settings.xml` 没生效 |
| 卷满 | `df -h /nexus-data` | 无 cleanup policy |

部署与 LDAP 认证细节见 [`02-install/Nexus制品仓库.md`](../02-install/Nexus制品仓库.md)。
