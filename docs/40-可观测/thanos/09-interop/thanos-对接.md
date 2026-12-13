---
title: thanos 对接
service: thanos
type: interop
env: [all]
version: 0.36.1
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/monitoring/
---

# thanos 对接

## 1 我在链路里的位置

**L5 的长期存储与统一查询层。** Prometheus 只留 3 天，长周期数据在我这儿；Grafana 默认查我。

```
Prometheus（retention 3d）
   │  remote-write / sidecar
   ▼
Thanos（query 10902 · store 10901 · objstore → S3 兼容）
   ▲
Grafana（数据源 thanos-main，默认）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 上游 | Prometheus | remote-write / sidecar gRPC | 数据入口 |
| 上游 | 对象存储 | S3 兼容（`thanos-objstore` ConfigMap） | 长期数据落点 |
| 下游 | Grafana | HTTP 10902 | 唯一查询入口 |
| 下游 | gateway | `https://thanos.corp.local`（Basic） | → `10.100.39.106:10902` |
| 被监控 | Prometheus | 自身指标 | 未单列 job |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| query 端口 | 10902 | **Grafana 只连这个** |
| store 端口 | 10901 | 内部 |
| objstore 配置 | ConfigMap `thanos-objstore` | 指向 S3/兼容存储 |
| 入口 | `https://thanos.corp.local` | Basic `monitoring` |

**Thanos 与 Prometheus 都当 Grafana 数据源是浪费的**：两个源查同一批指标但时间范围不同，看板会出现「7 天内正常、7 天前空白」的诡异现象。**只保留 Thanos 一个源**（当前已是默认），Prometheus 只作为抓取端。

## 4 关键配置

```yaml
# objstore（ConfigMap thanos-objstore）
type: S3
config:
  bucket: thanos
  endpoint: <对象存储地址>
  access_key: ...
  secret_key: ...
  insecure: true          # 自建 MinIO 用 http 时必须
```

```yaml
# Grafana 数据源（只有一个）
- name: Thanos
  uid: thanos-main
  type: prometheus
  url: http://thanos-query.monitoring.svc.cluster.local:10902
  isDefault: true
  jsonData: {timeInterval: 30s, httpMethod: POST}
```

## 5 自检

```bash
# ① query 活着
curl -s -o /dev/null -w '%{http_code}\n' http://thanos-query.monitoring:10902/-/ready
# 看到什么算成功：200

# ② 能查到数据
curl -s 'http://thanos-query.monitoring:10902/api/v1/query?query=up' | head -c 120
# 看到什么算成功：{"status":"success","data":{"result":[...

# ③ 历史数据能查（7 天前有没有）
curl -s "http://thanos-query.monitoring:10902/api/v1/query?query=up&time=$(date -d '-5 days' +%s)" | head -c 80
# 看到什么算成功：result 非空 → 长期存储在工作；空 → objstore 没接上

# ④ store 里挂了哪些
curl -s http://thanos-query.monitoring:10902/api/v1/stores | grep -o '"name":"[^"]*"' | head
# 看到什么算成功：至少列出 sidecar/store 一项

# ⑤ objstore 配置真的能读
kubectl -n monitoring get cm thanos-objstore -o yaml | grep -E 'type:|bucket:|endpoint:'
# 看到什么算成功：三个字段都有值
```

## 6 相关

- [thanos 说明](../01-guide/thanos-说明.md)
- [Prometheus 改造 Thanos 长期存储](../02-install/Prometheus改造Thanos长期存储.md)
- [监控与告警对接](../../../70-关联与对接/interop/07-config/监控与告警对接.md)
- [grafana 对接](../../grafana/09-interop/grafana-对接.md)
- [prometheus 对接](../../prometheus/09-interop/prometheus-对接.md)
