---
title: Grafana 运维手册
service: grafana
type: ops
env: [dev, test, prod]
version: 11.3.0
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/monitoring/grafana-dashboards/
---

# Grafana 运维手册

> 全站**唯一的看板出口**：12 张看板，只连两个数据源（`Thanos` 指标、`Elasticsearch` 日志）。注意链路不在 Grafana 里——看 trace 去 Jaeger。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| Grafana 本体、数据源、看板 provisioning | 数据本身准不准（Prometheus / ES） |
| 看板 JSON 的版本管理（存仓库） | 告警规则（Alertmanager） |
| 登录与权限（目前本地 admin） | 链路（Jaeger） |
| 变量与模板 | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n monitoring get pod -l app=grafana` | 1/1 | 重启后看板从 CM 重新加载 |
| 2 | 健康 | `curl -s http://grafana.monitoring.svc.cluster.local:3000/api/health` | `{"database":"ok"}` | `database: fail` = SQLite 损坏 |
| 3 | 数据源健康 | `curl -s -u admin:$GRAFANA_PASSWORD http://...:3000/api/datasources/1/health` | `{"status":"OK"}` | 逐个数（1=Thanos，2=ES） |
| 4 | 看板数 | `curl -s -u admin:$GRAFANA_PASSWORD http://...:3000/api/search?type=dash-db \| jq length` | 11 | 变少 = CM 没挂上 |
| 5 | 打开首页 | 浏览器 `https://grafana.corp.local` | 能登录，面板有数 | 面板空见 §4 |

## 3. 数据源（只有两个，别加第三个）

| 名称 | 类型 | 地址 | 用途 |
| --- | --- | --- | --- |
| `Thanos` | Prometheus | `http://thanos-query.monitoring.svc.cluster.local:10902` | 所有指标面板 |
| `Elasticsearch` | Elasticsearch | `http://elasticsearch.elk.svc.cluster.local:9200` | 日志面板 |

> 历史上有过 `tempo-main`、`loki`，2026-12-13 收敛后已删除。**不要再加回来**——日志只有 ELK，链路只走 Jaeger UI。

## 4. 面板"数据为空"的固定排查顺序

| 步骤 | 检查 | 结论 |
| --- | --- | --- |
| 1 | 数据源 health（§2 第 3 项） | 红 → 后端不通，先修数据源 |
| 2 | 右上角时间范围 | 选到了没数据的时间段（很常见） |
| 3 | 变量（`$node`、`$namespace`） | 选了个不存在的值 |
| 4 | 查询语句 | 在 Explore 里单独跑一遍 |
| 5 | 指标名是否还存在 | `curl thanos:10902/api/v1/label/__name__/values \| grep <指标>` |
| 6 | 该 Pod 是否重启过 | 重启导致 `rate()` 窗口内没数据，等 5 分钟 |

## 5. 看板的版本管理（最容易踩的坑）

看板以 JSON 存在 `manifests/monitoring/grafana-dashboards/*.json`（11 个），被打进
`monitoring/grafana-dashboards` ConfigMap，由 provisioning 挂到
`/var/lib/grafana/dashboards/`。

**这个 CM 约 380KB，超过 etcd 单对象 262144 字节的注解上限**，普通 `kubectl apply` 会报
`metadata.annotations: Too long: may not be more than 262144 bytes` 并且**静默不更新**。
必须用：

```bash
bash manifests/monitoring/grafana-dashboards/apply.sh
# 内部做的是：cp 只含 json → create cm --dry-run=client → apply --server-side --force-conflicts → rollout restart
```

改看板的完整流程：

```bash
# 1) UI 里调好（或走 API）
# 2) 从 API 把最新版拉回仓库对应 json（置 id=null、删 version，否则 apply 冲突）
# 3) 执行 apply.sh 重建 CM 并重启 Grafana
# 4) 重启后核对：看板数 11、变量默认值还在、改动还在
```

**为什么必须第 2、3 步都做**：在 UI/API 里改的只是内存对象，**Grafana 一重启就被 CM 里的
旧 JSON 覆盖**。历史上踩过一次——CM 因超限没 apply 成功，随后重启，所有变量修复全部回退。

细节与坑位清单见
[`../08-设计/Grafana看板梳理记录-2026-12-14.md`](../08-设计/Grafana看板梳理记录-2026-12-14.md) §4。

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 本体日志 | `kubectl -n monitoring logs deploy/grafana --tail=100` |
| provisioning 报错 | 同上，grep `provisioning` |
| 自身指标 | `/metrics`（`grafana_*`） |
| 登录记录 | 管理台 → Server Admin → Users |

## 7. 容量与水位

| 项 | 当前 | 说明 |
| --- | --- | --- |
| 看板 | 12 张 | 源在 `manifests/monitoring/grafana-dashboards/` |
| 数据源 | 2 个 | 保持 |
| SQLite 库 | 小（看板 + 用户） | 定期备份 `/var/lib/grafana/grafana.db` |
| 内存 | 数百 MiB | — |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 4 项 |
| 每周 | 抽查 3 张核心看板是否有数 |
| 每月 | 备份 `grafana.db`；核对看板 JSON 与线上一致 |
| 每季 | 清理废弃看板；评估接 Keycloak 登录（当前是本地 admin，属已知缺口） |

## 9. 变更与回退

- 改看板：走 §5 的流程
- 改数据源：管理台改，或 provisioning YAML 改后重启
- 回退：看板 JSON 在 git 里，`git revert` + 重新 apply

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 所有面板空 | 数据源 health | Thanos 挂了 / ES 挂了 |
| 只有日志面板空 | ES `_cluster/health` | ES 索引被删或查询语法变 |
| 看板打不开（404） | `/api/search` | CM 没挂上或 provisioning 失败 |
| `apply` 报 too long | — | 必须用 `bash manifests/monitoring/grafana-dashboards/apply.sh`（server-side） |
| 改了看板重启后回退 | `kubectl -n monitoring get cm grafana-dashboards -o json` | 改动只在内存，没回写 CM（见 §5） |
| 登录不了 | `logs \| grep auth` | 本地 admin 口令被改（在 `.env`） |