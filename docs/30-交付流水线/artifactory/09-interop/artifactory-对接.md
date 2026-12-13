---
title: artifactory 对接
service: artifactory
type: interop
env: [all]
version: 7.104.7
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/artifactory/
---

# artifactory 对接

## 1 我在链路里的位置

**L4 的通用制品库（现役）。** Jenkins 把 maven 产物 / 二进制包放进来，maven 和部署从这儿取。

```
mvn / Jenkins ──deploy──► Artifactory（router 8082）
                              ├── 本地仓库 build-artifacts（37 个版本）
                              ├── 远程仓库（代理 maven central）
                              └── postgres（元数据）

部署 / 其他系统 ◄──download──┘
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 认证 | 断了会怎样 |
|---|---|---|---|---|
| 上游 | Jenkins / mvn | HTTP `artifactory.corp.local:8082` | `ARTIFACTORY_ADMIN_PASS` 或 token | 制品上传/下载失败 |
| 上游 | postgres | 5432 | 内部 | Artifactory 起不来 |
| 上游 | keycloak | HTTPS | client `artifactory` | 只能本地 admin |
| 下游 | 部署脚本 | HTTP 下载 | 同上 | 取不到包，部署中断 |
| 被监控 | Prometheus | 未接 | — | 无容量趋势 |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 入口 | `https://artifactory.corp.local` → `10.109.31.47:8082` | 走 **router**，不是 8081 |
| 仓库 | `build-artifacts`（本地） | 当前 37 个版本 |
| 存储 | 20Gi 仓库卷 + 5Gi db | Longhorn |
| 与 Nexus 分工 | Artifactory = 现役；Nexus = 旧私服（只读兜底） | 不要把新包推到 Nexus |

**为什么走 8082 而不是 8081**：8081 是 artifactory 服务端口（JCR 内部），8082 是 router，负责把 UI/API/docker 分到正确后端。经 gateway 暴露的必须是 router。

## 4 关键配置

```xml
<!-- maven settings.xml 的仓库地址 -->
<url>http://artifactory.corp.local:8082/artifactory/build-artifacts</url>
```

```bash
# 上传一个制品（curl 直传，不依赖 mvn）
curl -u "admin:$ARTIFACTORY_ADMIN_PASS" -T ./target/app.jar \
  "http://artifactory.corp.local:8082/artifactory/build-artifacts/com/corp/app/1.2.6/app-1.2.6.jar"
# 看到什么算成功：返回 JSON {"checksums":{...},"uri":"..."}
```

## 5 自检

```bash
# ① 服务活着
curl -s -o /dev/null -w '%{http_code}\n' http://artifactory.corp.local:8082/artifactory/api/system/ping
# 看到什么算成功：200

# ② ping 内容
curl -s http://artifactory.corp.local:8082/artifactory/api/system/ping
# 看到什么算成功：OK

# ③ 仓库存在
curl -s -u "admin:$ARTIFACTORY_ADMIN_PASS" \
  http://artifactory.corp.local:8082/artifactory/api/repositories | grep -o '"key":"build-artifacts"'
# 看到什么算成功：输出该字符串

# ④ 版本在不在
curl -s -u "admin:$ARTIFACTORY_ADMIN_PASS" \
  "http://artifactory.corp.local:8082/artifactory/api/search/artifact?name=app-1.2.6.jar&repos=build-artifacts" | head -c 200
# 看到什么算成功：results 数组非空

# ⑤ 存储余量
curl -s -u "admin:$ARTIFACTORY_ADMIN_PASS" \
  http://artifactory.corp.local:8082/artifactory/api/storageinfo | grep -o '"usedSpace":"[^"]*"'
# 看到什么算成功：输出已用空间
```

## 6 相关

- [artifactory 说明](../01-guide/artifactory-说明.md)
- [JFrog 制品库使用手册](../06-runbook/JFrog制品库使用手册.md)
- [SonarQube 与 Artifactory](../../sonarqube/02-install/Sonar与Artifactory.md)
- [流水线与制品对接](../../../70-关联与对接/interop/07-config/流水线与制品对接.md)
- [nexus 对接](../../nexus/09-interop/nexus-对接.md)
