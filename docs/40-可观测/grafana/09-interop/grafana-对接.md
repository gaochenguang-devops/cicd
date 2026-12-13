---
title: grafana 对接
service: grafana
type: interop
env: [all]
version: 11.3.0
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/monitoring/
---

# grafana 对接

## 1 我在链路里的位置

**L5 的唯一展示层。** 我不产生数据，只连两个源。

```
Thanos（指标，默认）──┐
                      ├──► Grafana ──► 用户（https://grafana.corp.local）
Elasticsearch（日志）─┘         ▲
                                └── OIDC 登录 → keycloak
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 上游 | Thanos query | HTTP 10902，uid `thanos-main` | 全部指标面板 |
| 上游 | Elasticsearch | HTTP 9200，index `k8s-logs-*`，uid `es-main` | 日志面板 |
| 上游 | keycloak | HTTPS | client `grafana`（保留本地 admin 逃生） |
| 下游 | gateway | `https://grafana.corp.local` → `10.106.157.157:3000` | 无 Basic |
| 被监控 | Prometheus | 3000 `/metrics` | job `grafana` |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 数据源定义 | ConfigMap `grafana-datasource`（两个 yaml） | 文件式 provision，**不要在 UI 里加源**（重启即丢） |
| 看板定义 | ConfigMap `grafana-dashboards`（12 个） | 同上，UI 改的会被覆盖 |
| provider | ConfigMap `grafana-dashboard-provider` | 指向挂载目录 |
| admin | `admin` / `GRAFANA_ADMIN_PASS` | secret `grafana-admin` |

## 4 关键配置

```yaml
# 只允许一个 Prometheus 类源，指向 Thanos
- name: Thanos
  uid: thanos-main
  type: prometheus
  url: http://thanos-query.monitoring.svc.cluster.local:10902
  isDefault: true
  editable: false          # 防止 UI 误改
```

**`editable: false` 的意义**：provisioned 数据源在 UI 里改会提示「cannot edit」，但有人会去改 ConfigMap 后不重启——`editable: false` 至少让 UI 上明确不可动，减少误操作。

## 5 自检

```bash
# ① 活着
curl -s -o /dev/null -w '%{http_code}\n' https://grafana.corp.local/api/health
# 看到什么算成功：200

# ② 健康内容
curl -s https://grafana.corp.local/api/health
# 看到什么算成功：{"database":"ok","version":"11.3.0",...}

# ③ 数据源列表（应有且只有两个）
curl -s -u admin:$GRAFANA_ADMIN_PASS https://grafana.corp.local/api/datasources \
  | grep -o '"name":"[^"]*"'
# 看到什么算成功：Thanos、Elasticsearch

# ④ 数据源能连通（Grafana 自己测）
curl -s -u admin:$GRAFANA_ADMIN_PASS -X POST \
  https://grafana.corp.local/api/datasources/uid/thanos-main/health
# 看到什么算成功：{"status":"OK"}

# ⑤ 看板有没有加载满 12 个
curl -s -u admin:$GRAFANA_ADMIN_PASS 'https://grafana.corp.local/api/search?type=dash-db' | grep -o '"uid"' | wc -l
# 看到什么算成功：接近 12
```

## 6 面板空白的三个根因（按概率）

| 根因 | 判据 | 修法 |
|---|---|---|
| 数据源指向 Prometheus 而非 Thanos | 7 天前空白、近期有 | 改 datasource 的 url 到 10902 |
| PromQL 标签不匹配（如 `job="node"` vs `job="node-exporter"`） | 单面板空、其他正常 | Explore 里跑原始指标看真实标签 |
| 老面板类型已废弃（`graph`/`singlestat`） | 面板显示 "Panel plugin not found" | 换 `timeseries` / `stat` |

## 7 相关

- [grafana 说明](../01-guide/grafana-说明.md)
- [Grafana 看板体系](../08-design/Grafana看板体系.md)
- [监控与告警对接](../../../70-关联与对接/interop/07-config/监控与告警对接.md)
- [thanos 对接](../../thanos/09-interop/thanos-对接.md)
- [elk 对接](../../elk/09-interop/elk-对接.md)
