---
title: Harbor 运维手册
service: harbor
type: ops
env: [dev, test, prod]
version: v2.15.4
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/harbor/
---

# Harbor 运维手册

> 全站镜像的唯一来源（6 个项目：`library`、`apps`、`trivy` 等）。它挂了 → 新 Pod 拉不到镜像 → 部署全失败，但**已运行的 Pod 不受影响**（镜像已在本地）。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| Harbor 各组件（core/registry/portal/jobservice/db/redis/trivy） | 镜像内容本身（构建方负责） |
| 项目、配额、保留策略、GC | 漏洞修复（Trivy 只报不修） |
| Registry 存储（30Gi PVC） | 各命名空间的 `harbor-regcred` |
| 复制/代理缓存（如启用） | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 全部组件 | `kubectl -n harbor get pod` | core/registry/portal/jobservice/db/redis 全 1/1 | jobservice 挂 = GC 与扫描都停 |
| 2 | 健康接口 | `curl -sk https://harbor.corp.local/api/v2.0/health` | `{"status":"healthy"}` | 单项不健康看对应组件日志 |
| 3 | 存储水位 | `kubectl -n harbor exec deploy/harbor-registry -- df -h /storage` | < 80%（30Gi 卷） | 跑 GC + 清旧 tag |
| 4 | 磁盘实际占用 | `du -sh /data/harbor` | 与卷容量匹配 | — |
| 5 | 拉取能力 | `docker pull harbor.corp.local/library/nginx:1.27-alpine` | 成功 | 401 = 凭据；502 = core 异常 |
| 6 | 扫描队列 | 管理台 → 项目 → 扫描 | 无长期 pending | jobservice 或 Trivy 卡住 |

## 3. 组件职责（排障时先定位到谁）

| 组件 | 管什么 | 挂了什么症状 |
| --- | --- | --- |
| `harbor-core` | API、认证、项目逻辑 | 页面打不开、API 401/502 |
| `harbor-registry` | 实际存镜像层 | push/pull 报 `blob unknown` |
| `harbor-portal` | Web UI 静态资源 | 页面白屏但 API 正常 |
| `harbor-jobservice` | GC、复制、扫描任务 | 任务一直 pending |
| `harbor-db`（PG16） | 元数据 | 全部 API 报错 |
| `harbor-redis` | 会话与缓存 | 登录态丢失、偶发 500 |
| `trivy` | 漏洞扫描 | 扫描结果为空 |

## 4. 垃圾回收（GC，最重要的例行操作）

GC 会**短暂锁住 registry**（只读），所以放在没人发版的窗口。

```bash
# 1) 先看能回收多少（dry run，不删）
# 管理台 → 系统管理 → 垃圾回收 → 立即执行垃圾回收 → 勾选"仅试运行"

# 2) 确认无误后正式跑（不勾试运行）

# 3) 命令行触发（需要 admin 凭据）
curl -sk -u admin:$HARBOR_ADMIN_PASSWORD -X POST \
  "https://harbor.corp.local/api/v2.0/system/gc/schedule" \
  -H 'Content-Type: application/json' \
  -d '{"schedule":{"type":"Manual"},"parameters":{"delete_untagged":true,"dry_run":false}}'
```

> `delete_untagged=true` 会删掉所有无 tag 的 manifest——**包括构建中间层**。确认没有"只按 digest 引用"的场景再开。

## 5. 配额与保留策略

```bash
# 看项目配额
curl -sk -u admin:$HARBOR_ADMIN_PASSWORD "https://harbor.corp.local/api/v2.0/quotas" | jq

# 建议的保留策略（每个项目）
# 保留最近 10 个 tag + 最近 30 天；其余按天清理
```

| 项目 | 用途 | 建议配额 |
| --- | --- | --- |
| `library` | 基础镜像（nginx/postgres/redis 等） | 不设上限，但按月清旧 tag |
| `apps` | 业务镜像（maven-demo 等） | 按发版频率留 20~30 个 tag |
| `trivy` | 扫描器自身镜像 | 1~2 个 |

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| core | `kubectl -n harbor logs deploy/harbor-core --tail=100` |
| registry | `kubectl -n harbor logs deploy/harbor-registry --tail=100` |
| jobservice | `kubectl -n harbor logs deploy/harbor-jobservice --tail=100` |
| 审计日志 | 管理台 → 审计日志（谁 push/pull/删了镜像） |
| 指标 | Prometheus 抓 `harbor_*`；看板「镜像仓库」 |

## 7. 容量与水位

| 项 | 当前 | 阈值 |
| --- | --- | --- |
| Registry PVC | 30Gi | 80% 必须 GC |
| `/data/harbor` | 约 15G | — |
| 项目数 | 6 | — |
| 镜像仓库数 | `library` 34 个 | — |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 3 项 |
| 每周 | 看 Trivy 新增 Critical；清 `apps` 里超过保留期的 tag |
| 每月 | 跑一次 GC（dry run → 正式）；核对配额 |
| 每季 | 复核项目权限（谁是谁的成员）；验证从 Harbor 拉镜像的灾备路径 |

## 9. 变更与回退

- 改配置（`harbor.yml` / Helm values）：`helm upgrade` 或改 CM + 滚动重启
- 升级：见 `04-升级/`
- 回退：见 `05-回退/`；数据库回退用 PG dump，registry 目录回退用 tar 备份

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 部署时 `ImagePullBackOff` | `kubectl describe pod \| grep -A3 Events` | 镜像不存在 / `harbor-regcred` 缺失 / tag 写错 |
| push 报 `413` | 看网关 `client_max_body_size` | 大镜像被网关截断 |
| 页面能开但 push 失败 | `kubectl -n harbor logs deploy/harbor-registry` | registry 存储满或证书问题 |
| 扫描一直 pending | `kubectl -n harbor logs deploy/harbor-jobservice` | jobservice 卡死，重启它 |
| 拉取 401 | `kubectl -n <ns> get secret harbor-regcred` | regcred 口令过期 |