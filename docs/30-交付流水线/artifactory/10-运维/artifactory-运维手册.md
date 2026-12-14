---
title: Artifactory 运维手册
service: artifactory
type: ops
env: [dev, test, prod]
version: OSS 7.104.7
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/artifactory/
---

# Artifactory 运维手册

> 现役制品库（jar / sha256 / build-info）。OSS 版限制很多：**没有 OIDC、不能 REST 建仓、不能按仓库授权**，只能 `admin` + LDAP 直连。这些限制决定了运维方式，别指望它像 Pro 版那样。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| Artifactory 本体、router、PG16 | 制品内容（构建产物） |
| 仓库结构、保留策略、清理 | 依赖解析（Maven 侧配置） |
| LDAP 直连认证 | 镜像（那是 Harbor 的事） |
| 存储与 GC | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n artifactory get pod` | `artifactory-*` 1/1、`artifactory-db-*` 1/1 | 启动约 1~2 分钟 |
| 2 | ping | `curl -s -o /dev/null -w '%{http_code}' http://artifactory.corp.local/artifactory/api/system/ping` | 200 | 503 = 正在启动或 DB 不通 |
| 3 | 存储 | `kubectl -n artifactory exec deploy/artifactory -- df -h /var/opt/jfrog` | < 80% | 清旧制品 |
| 4 | 上传能力 | `curl -u admin:$ARTIFACTORY_PASSWORD -T /etc/hostname http://artifactory.corp.local/artifactory/<repo>/probe.txt` | 201 | 401 = 口令；403 = 权限 |
| 5 | 数据库 | `kubectl -n artifactory logs deploy/artifactory-db --tail=50` | 无异常 | 连接数打满会全站 503 |
| 6 | 二进制存储 | 管理台 → Admin → Storage | 使用率 < 80% | 见 §4 |

## 3. 组件与端口

| 组件 | 作用 | 入口 |
| --- | --- | --- |
| `artifactory` | 主服务（Java） | 8081/8082 |
| `artifactory-router` | 统一路由（对外只暴露它） | ClusterIP `10.109.31.47:8082` |
| `artifactory-db` | PG 16 | 内部 |

对外只走网关 → `artifactory-router:8082`。

## 4. 清理与 GC

```bash
# 1) 看各仓库占用
curl -u admin:$ARTIFACTORY_PASSWORD \
  "http://artifactory.corp.local/artifactory/api/storage/<repo>?stats" | jq

# 2) 删旧构建（按路径规则，先 dry run）
# 建议用 AQL 查询出候选，再逐批删
curl -u admin:$ARTIFACTORY_PASSWORD -X POST \
  "http://artifactory.corp.local/artifactory/api/search/aql" \
  -H 'Content-Type: text/plain' \
  -d 'items.find({"repo":"libs-release","created":{"$before":"90d"}}).limit(100)' | jq

# 3) 删除后跑 GC
# 管理台 → Admin → Advanced → Maintenance → Garbage Collection（或等自动任务）
```

> OSS 版**没有 REST 建仓能力**，新建仓库只能走 UI。

## 5. 认证与权限（OSS 的限制）

| 项 | 现状 | 说明 |
| --- | --- | --- |
| 登录方式 | LDAP 直连（UI bind） | 无 OIDC，不接 Keycloak |
| 管理员 | `admin` + `.env` 里的口令 | — |
| 细粒度授权 | 只能按仓库（`/api/security/*` 返回 Pro-only） | 无法按路径/组授权 |
| token | 支持 access token | 流水线用 token 而非口令 |

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 主日志 | `kubectl -n artifactory logs deploy/artifactory --tail=200` |
| 请求日志 | `.../logs/artifactory-request.log`（容器内） |
| 审计 | 管理台 → Admin → Advanced → Auditing |
| 指标 | Prometheus 抓 `/router/api/v1/system/metrics/prometheus`（如已开） |

## 7. 容量与水位

| 项 | 当前 | 阈值 |
| --- | --- | --- |
| 数据目录 | 466M（`/data/artifactory`） | 80% |
| 二进制存储 | 默认 `default` filestore | 80% 触发 GC |
| 内存 | 约 2.5 GiB | 全站最高之一，注意节点水位 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 3 项 |
| 每周 | 看存储增长；清 90 天前的 snapshot |
| 每月 | GC；`pg_dump` 备份；核对 LDAP 用户能登 |
| 每季 | 评估是否迁移到 Nexus/其他（OSS 限制太多，属技术债） |

## 9. 变更与回退

- 改配置：改 CM/values → 滚动重启（启动慢，给足 180s）
- 升级：见 `04-升级/`
- 回退：见 `05-回退/`；数据回退靠 PG dump + filestore 目录

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 503 一直不恢复 | `kubectl -n artifactory logs deploy/artifactory \| grep -i 'database'` | PG 没起来 / 连接池满 |
| 上传 403 | 用 token 重试 | OSS 无细粒度授权，用户不在仓库权限里 |
| 页面能开但下载 404 | `curl -I <artifact-url>` | 制品被清理或路径大小写不符 |
| 磁盘增长快 | `du -sh /data/artifactory/*` | snapshot 没清 |