---
title: nexus 对接
service: nexus
type: interop
env: [all]
version: 3
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/nexus/
---

# nexus 对接

## 1 我在链路里的位置

**L4 的历史包袱，仍在服务 maven 依赖。** 新制品走 Artifactory，但 `mvn` 拉依赖还会经我。

```
mvn / Jenkins ──pull──► Nexus（8081）──► 远程代理（maven central）
                           └── nexus-data 10Gi（local-nexus，非 Longhorn）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 认证 | 断了会怎样 |
|---|---|---|---|---|
| 上游 | Jenkins / mvn | HTTP `nexus.corp.local:8081` | `NEXUS_ADMIN_PASS` | 依赖拉不到，构建红 |
| 上游 | 上游 maven 中央仓 | HTTPS（外部） | 代理 | 首次拉依赖失败 |
| 下游 | 无（被拉） | — | — | — |
| 被监控 | Prometheus | 未接 | — | — |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 入口 | `https://nexus.corp.local` → `10.109.163.229:8081` | — |
| 镜像 | `nexus3:latest` | **隐患**：跨大版本自动升级会损坏 `nexus-data` 格式且不可回退 |
| 存储 | `nexus-data` 10Gi，SC `local-nexus` | 不在 Longhorn，**无快照** |
| 定位 | 只读兜底 | 新包不要推这里 |

## 4 关键配置

```xml
<!-- settings.xml：仓库顺序决定"先找谁" -->
<mirror>
  <id>nexus</id>
  <mirrorOf>*</mirrorOf>
  <url>http://nexus.corp.local:8081/repository/maven-public/</url>
</mirror>
```

## 5 自检

```bash
# ① 服务活着
curl -s -o /dev/null -w '%{http_code}\n' http://nexus.corp.local:8081/service/rest/v1/status
# 看到什么算成功：200

# ② 状态内容
curl -s http://nexus.corp.local:8081/service/rest/v1/status/check
# 看到什么算成功：{"available":true,...}

# ③ 一个依赖能不能拉到（最终判据）
curl -s -o /dev/null -w '%{http_code}\n' \
  http://nexus.corp.local:8081/repository/maven-public/org/springframework/spring-core/maven-metadata.xml
# 看到什么算成功：200

# ④ 数据盘余量
kubectl -n nexus exec deploy/nexus -- df -h /nexus-data
# 看到什么算成功：Use% < 80%

# ⑤ 镜像版本（确认没有偷偷升级）
kubectl -n nexus get deploy nexus -o jsonpath='{.spec.template.spec.containers[0].image}'
# 看到什么算成功：与登记版本一致（若是 :latest 说明随时可能变）
```

## 6 已知风险

| 风险 | 后果 | 建议 |
|---|---|---|
| 镜像 `:latest` | 重启即可能跨大版本升级 | 钉死为 `3.7x.y`，升级前备份 `nexus-data` |
| 无快照（local-nexus） | 盘坏即丢 | tar 备份 `nexus-data`，或迁到 Longhorn |
| 与 Artifactory 双私服 | 依赖来源不确定 | 只保留一个 mirror，另一个置只读 |

## 7 相关

- [nexus 说明](../01-guide/nexus-说明.md)
- [Nexus 制品仓库](../02-install/Nexus制品仓库.md)
- [Nexus 回退](../05-rollback/Nexus-回退.md)
- [artifactory 对接](../../artifactory/09-interop/artifactory-对接.md)
- [流水线与制品对接](../../../70-关联与对接/interop/07-config/流水线与制品对接.md)
