---
title: Artifactory 使用手册
service: artifactory
type: usage
env: [dev, test, prod]
version: 7.104.7
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/artifactory/
---

# Artifactory 使用手册

> 只干三件事：**传一个包、取回一个包、删旧包腾空间**。

## 1. 开始之前

```bash
kubectl -n artifactory get pod                       # artifactory 1/1，artifactory-db 1/1
curl -sk -o /dev/null -w '%{http_code}\n' https://artifactory.corp.local/ui/   # 200
```

**判据**：两个 Pod 都 Running，UI 返回 200。

**注意**：OSS 版启动约 2~3 分钟（DB 初始化 + 建默认仓库），刚部署完打不开是正常的。

## 2. 第一次上手：传一个包再取回来（3 分钟）

### 第 1 步：确认仓库存在

```bash
curl -sk -u admin:$ARTIFACTORY_ADMIN_PASS \
  "https://artifactory.corp.local/artifactory/api/repositories?type=local" | jq -r '.[].key'
```

**看到什么**：列表里有 `build-artifacts`。没有就建一个：

```bash
curl -sk -u admin:$ARTIFACTORY_ADMIN_PASS -X PUT \
  "https://artifactory.corp.local/artifactory/api/repositories/build-artifacts" \
  -H 'Content-Type: application/json' \
  -d '{"rclass":"local","packageType":"maven","description":"构建产物归档"}'
```

### 第 2 步：上传

```bash
curl -sk -u admin:$ARTIFACTORY_ADMIN_PASS -T target/maven-demo-1.0.10.jar \
  "https://artifactory.corp.local/artifactory/build-artifacts/com/corp/maven-demo/1.0.10/maven-demo-1.0.10.jar"
```

**关键**：URL 路径就是 `group/artifact/version/file`，**目录要自己写**，Artifactory 会自动建。路径写错就会散落在奇怪的目录下。

**成功标志**：返回 JSON 里有 `"checksums":{"sha256":"..."}`。

### 第 3 步：验证能取回

```bash
# 看文件信息（含 size / md5 / sha256）
curl -sk -u admin:$ARTIFACTORY_ADMIN_PASS \
  "https://artifactory.corp.local/artifactory/api/storage/build-artifacts/com/corp/maven-demo/1.0.10/maven-demo-1.0.10.jar" | jq '{size, checksums}'

# 下载并核对 md5
curl -sk -u admin:$ARTIFACTORY_ADMIN_PASS -o /tmp/x.jar \
  "https://artifactory.corp.local/artifactory/build-artifacts/com/corp/maven-demo/1.0.10/maven-demo-1.0.10.jar"
md5sum /tmp/x.jar
```

**成功标志**：`md5sum` 输出与上一步 `checksums.md5` **完全一致**。不一致说明传输被截断（看 nginx 的 body size 限制）。

### 第 4 步：列出某版本的所有制品

```bash
curl -sk -u admin:$ARTIFACTORY_ADMIN_PASS \
  "https://artifactory.corp.local/artifactory/api/storage/build-artifacts/com/corp/maven-demo/1.0.10" \
  | jq -r '.children[].uri'
```

**输出示例**：

```
/maven-demo-1.0.10.jar
/maven-demo-1.0.10.pom
/maven-demo-1.0.10-sources.jar
```

## 3. 日常任务

### 任务 A：用 AQL 批量查（找旧版本）

```bash
curl -sk -u admin:$ARTIFACTORY_ADMIN_PASS -X POST \
  "https://artifactory.corp.local/artifactory/api/search/aql" \
  -H 'Content-Type: text/plain' \
  --data 'items.find({"repo":"build-artifacts","type":"file","name":{"$match":"*.jar"}}).sort({"$desc":["created"]}).limit(20)'
```

**输出**：20 条记录，含 `repo / path / name / size / created`。

**用途**：清理前先看清楚有哪些、多大。

### 任务 B：删一个版本（腾空间）

```bash
# 删某个版本的整个目录（不用递归参数，给目录路径即可）
curl -sk -u admin:$ARTIFACTORY_ADMIN_PASS -X DELETE \
  "https://artifactory.corp.local/artifactory/build-artifacts/com/corp/maven-demo/1.0.3"
```

**注意**：删了文件，**磁盘不会立即释放**——blob 还在。要跑垃圾回收：

UI → `Administration → Maintenance → Garbage Collection` → `Run Now`，或：

```bash
curl -sk -u admin:$ARTIFACTORY_ADMIN_PASS -X POST \
  "https://artifactory.corp.local/artifactory/api/system/storage/gc"
```

**成功标志**：GC 日志里有 `Deleted X blobs`。之后 `df -h` 才降下来。

### 任务 C：在 Maven 里把它当仓库用

`pom.xml` 加：

```xml
<distributionManagement>
  <repository>
    <id>artifactory</id>
    <url>https://artifactory.corp.local/artifactory/build-artifacts</url>
  </repository>
</distributionManagement>
```

`~/.m2/settings.xml` 加凭据：

```xml
<server>
  <id>artifactory</id>
  <username>admin</username>
  <password>${env.ARTIFACTORY_ADMIN_PASS}</password>
</server>
```

然后 `mvn deploy` 直接上传，比 curl 省事。

### 任务 D：让流水线上传制品

Jenkins 共享库的高层用法：

```groovy
publishToArtifactory(
  repo: 'build-artifacts',
  group: 'com.corp',
  artifact: 'maven-demo',
  version: "${TAG}-${SHA8}",
  file: 'target/maven-demo.jar'
)
```

底层就是任务里的 curl。**version 一定要用 `tag-sha8`**，不要用构建号，否则和 Harbor 的 tag 对不上。

### 任务 E：磁盘快满了怎么办

```bash
kubectl -n artifactory exec artifactory-0 -- df -h /var/opt/jfrog/artifactory
```

三步处理：

1. 按任务 A 查出最大的旧版本
2. 按任务 B 删除 + GC
3. 还满 → 扩 PVC（`kubectl -n artifactory patch pvc ...`），或把 `build-artifacts` 的保留策略定为「只留最近 20 个版本」

### 任务 F：UI 打不开 / 502

```bash
kubectl -n artifactory get pod
kubectl -n artifactory logs artifactory-0 --tail=80 | grep -iE 'error|fail|refused'
kubectl -n artifactory logs artifactory-db-0 --tail=30
```

| 现象 | 原因 | 修法 |
|---|---|---|
| 日志里 `Connection refused` 到 PG | PG 没起 / 密码不对 | 看 `artifactory-db` 是否 Running |
| `OutOfMemoryError` | JVM 堆不够 | 调 `resources.limits.memory` |
| 一直 `Starting...` | 首次初始化慢 | 等 10 分钟，仍不行看 `catalina.out` |
| 502 但 Pod Running | nginx 到后端超时 | 重启 Pod |

```bash
kubectl -n artifactory rollout restart deploy/artifactory
```

## 4. 权限与角色

| 角色 | 权限 |
|---|---|
| admin | 全部 |
| 仓库级 `deploy` | 只能上传 |
| 仓库级 `read` | 只能下载 |

**建议**：给 Jenkins 建一个只有 `build-artifacts` 的 `deploy` 权限账号，别用 admin。admin 泄露等于整个仓库可删。

## 5. 三条红线

1. **不要用 `1.0.0-SNAPSHOT` 覆盖式上传**。Artifactory 默认允许同路径覆盖，一旦覆盖，之前那个版本就永久没了，且 md5 变了没人知道。
2. **不要只删文件不跑 GC**。看起来删了，磁盘一点没降，等到真满的时候再 GC 已经晚了。
3. **不要把 `artifactory-db` 的 PG 删了**。仓库配置、权限、用户全在 PG 里，文件还在但「不知道属于哪个仓库」，等于全废。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| 上传 401 | `curl -u admin:$ARTIFACTORY_ADMIN_PASS` 加引号 | 密码含特殊字符没转义 |
| 上传 413 | 看 nginx `client_max_body_size` | 包太大 |
| 上传成功但路径乱 | `api/storage/<repo>` 看目录树 | URL 里 group 写错 |
| 下载 md5 不符 | `ls -l` 比 size | 传输截断 / 代理缓存 |
| 删了空间没降 | `POST api/system/storage/gc` | 没跑 GC |
| UI 登录 500 | `logs artifactory-0 \| grep -i oidc` | Keycloak client 配置错 |

和 Nexus 的分工见 [`../../30-交付流水线/nexus/01-guide/nexus-说明.md`](../../nexus/01-guide/nexus-说明.md)。
