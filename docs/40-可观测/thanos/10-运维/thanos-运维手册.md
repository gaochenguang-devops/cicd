---
title: Thanos 运维手册
service: thanos
type: ops
env: [dev, test, prod]
version: v0.36.1
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/thanos/
---

# Thanos 运维手册

> 只干一件事：**把 Prometheus 的指标长期存起来**（对象存储 MinIO），并让 Grafana 能一次性查完"最近 1 周 + 历史"。它是 Grafana 的指标数据源。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| query / store / compactor 三个组件 | Prometheus 抓什么（`prometheus/`） |
| 对象存储（MinIO）的桶与容量 | 看板怎么画（`grafana/`） |
| 降采样与保留策略 | 告警（Alertmanager） |
| 数据源可用性 | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 三个组件 | `kubectl -n monitoring get pod -l app.kubernetes.io/name=thanos` | query/store/compactor 各 1/1 | compactor 挂 = 不降采样，空间涨快 |
| 2 | query 可达 | `curl -s -o /dev/null -w '%{http_code}' http://thanos-query.monitoring.svc.cluster.local:10902/-/healthy` | 200 | 502 = query 挂了 |
| 3 | store 连通 | `curl -s http://thanos-query...:10902/api/v1/stores \| jq '.data[] \| {name,lastCheck,lastError}'` | 无 `lastError` | 有错 = 对象存储或 sidecar 断 |
| 4 | 数据能查 | `curl -s 'http://thanos-query...:10902/api/v1/query?query=up'` | 有结果 | 空 = 数据源断了 |
| 5 | 对象存储 | `kubectl -n minio get pod` + 管理台 | MinIO 可用，桶有增长 | 见 §4 |
| 6 | compactor | `kubectl -n monitoring logs deploy/thanos-compactor --tail=50` | 无 `halt` / `overlaps` | 有 overlaps 要人工处理 |

## 3. 三个组件各干什么

| 组件 | 作用 | 挂了什么症状 |
| --- | --- | --- |
| `thanos-query` | 统一查询入口（Grafana 连它） | Grafana 指标图全空 |
| `thanos-store` | 把对象存储里的块当"远端存储"提供查询 | 查历史（>1 周）没数据 |
| `thanos-compactor` | 合并块、降采样（5m/1h）、执行保留 | 空间涨得快、查询变慢 |

## 4. 对象存储（MinIO）

```bash
# 桶里有什么
kubectl -n minio exec <minio-pod> -- mc ls local/thanos

# 容量
kubectl -n minio exec <minio-pod> -- mc du local/thanos

# 桶策略（应为私有）
kubectl -n minio exec <minio-pod> -- mc anonymous get local/thanos
```

**注意**：MinIO 的数据也在 PVC 上，磁盘满了会导致 compactor 失败、Prometheus remote-write 报错。水位阈值 80%。

## 5. 降采样与保留

| 项 | 现状 | 说明 |
| --- | --- | --- |
| 原始分辨率 | 15s（跟随 Prometheus） | 保留由 compactor 的 `--retention.resolution-raw` 控制 |
| 5 分钟降采样 | 开启 | 用于中长期查询 |
| 1 小时降采样 | 开启 | 用于跨月趋势 |
| 保留期 | 按 compactor 参数 | 未显式延长时，与 Prometheus 1 周接近 |

调整保留（改 compactor 参数后重启）：

```bash
# 例：原始 30 天、5m 保留 180 天、1h 永久
--retention.resolution-raw=30d
--retention.resolution-5m=180d
--retention.resolution-1h=0d
```

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| query | `kubectl -n monitoring logs deploy/thanos-query --tail=100` |
| store | `kubectl -n monitoring logs deploy/thanos-store --tail=100` |
| compactor | `kubectl -n monitoring logs deploy/thanos-compactor --tail=100` |
| 自身指标 | `thanos_compact_*`、`thanos_objstore_*` |

## 7. 容量与水位

| 项 | 阈值 | 动作 |
| --- | --- | --- |
| MinIO 桶容量 | 80% | 缩保留期 / 扩 PVC |
| compactor 内存 | 随块数增长 | 块太多时限制并发 `--compact.concurrency` |
| 查询延迟 | > 10s | 检查 store 是否在扫太多块 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 全部 |
| 每周 | 看桶增长；看 compactor 有没有报错 |
| 每月 | 核对保留策略是否按预期删数据 |
| 每季 | 演练"只靠 Thanos 查 30 天前数据"（验证降采样可用） |

## 9. 变更与回退

- 改参数：改 Deployment 参数 → 滚动重启（compactor 重启会中断当前合并，不影响已有数据）
- 回退：见 `05-回退/Thanos-回退.md`；最坏情况是断开 Thanos，Grafana 直接连 Prometheus（只丢历史）

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| Grafana 指标全空 | `curl thanos-query:10902/-/healthy` | query 挂了 / 数据源地址变了 |
| 只能查最近 1 周 | `/api/v1/stores` | store 没连上对象存储 |
| 磁盘涨得快 | `mc du local/thanos` | compactor 没跑，旧块没删 |
| 查询超时 | compactor 日志 | 块太多未合并，或 store 在扫冷数据 |
| remote-write 报错 | Prometheus 日志 | MinIO 满 / 凭据错 |