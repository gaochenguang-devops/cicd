---
title: Thanos 运维手册
service: thanos
type: ops
env: [dev, test, prod]
version: v0.36.1
status: active
owner: Morning
updated: 2026-12-15
paths: manifests/monitoring/
---

# Thanos 运维手册

> 只干一件事：**把 Prometheus 的指标长期存起来**（对象存储 MinIO），并让 Grafana 能一次性查完"最近 1 周 + 历史"。它是 Grafana 唯一的指标数据源。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| sidecar / query / store / compactor 四个组件 | Prometheus 抓什么（`prometheus/`） |
| 对象存储（MinIO）的桶与容量 | 看板怎么画（`grafana/`） |
| 降采样与保留策略 | 告警路由（`alertmanager/`） |
| 数据源可用性与自监控 | — |

## 2. 每天 5 分钟巡检

```bash
NS=monitoring
# ① 四个组件（label 是 app，不是 app.kubernetes.io/name）
kubectl -n $NS get pod -l 'app in (thanos-query,thanos-store,thanos-compactor)'
kubectl -n $NS get pod -l app=prometheus -o jsonpath='{.items[0].spec.containers[*].name}'
# ② 抓取是否全 up（应输出 5 条，全部 1）
kubectl -n $NS exec deploy/prometheus -c prometheus -- \
  wget -qO- --post-data='query=up{job=~"thanos-.*|minio"}' http://127.0.0.1:9090/api/v1/query
```

| # | 检查项 | 期望 | 异常动作 |
| --- | --- | --- | --- |
| 1 | 四个组件 | query/store/compactor 各 1/1，prometheus Pod 内 2 个容器（含 sidecar） | 见 §10 |
| 2 | `up{job=~"thanos-.*\|minio"}` | 5 条全 1 | 为 0 的那个组件看 Pod 事件与日志 |
| 3 | 距上次成功写 S3 | `< 7200s` | 超 3h 触发 `ThanosBucketUploadStalled`，见 §7 |
| 4 | `thanos_compact_halted` | `0` | 为 1 = 已熔断，见 §7 |
| 5 | `thanos_bucket_store_blocks_loaded` | `> 0`（当前 11） | 为 0 = 历史数据查不到，见 §10 |
| 6 | 看板 | `https://grafana.corp.local` → `Thanos / 长期存储与对象存储` 全绿 | 见 §6 |

## 3. 四个组件各干什么

| 组件 | 作用 | 挂了什么症状 |
| --- | --- | --- |
| `thanos-sidecar` | 与 Prometheus 同 Pod，把每 2h 压实出的块传进 MinIO | 近期数据仍能查（本地 TSDB），**但 30 天归档从此断流**，且当时不会有任何报错 |
| `thanos-query` | 统一查询入口（Grafana 连它，`:10902`） | Grafana 指标图全空 |
| `thanos-store` | 把 MinIO 里的块挂成 StoreAPI 供 Query 检索 | 查历史（>3 天）没数据，最近数据还能查（走 sidecar 直连） |
| `thanos-compactor` | 合并 2h 块为 12h/24h、降采样、按保留策略删除 | 块越积越多、查询变慢、磁盘涨；**不会立刻丢数据** |

**关键区别**：sidecar 和 compactor 故障都属于"组件还活着、数据已经不对"的静默失败，`up` 和 `TargetDown` 都发现不了——这正是 2026-12-14 补自监控和 4 条告警的原因。

## 4. 对象存储（MinIO）

MinIO 与 Thanos 同在 `monitoring` 命名空间（不是独立 `minio` 命名空间），数据在宿主机 `/data/thanos/minio`。

```bash
# 桶大小（宿主机直接算，镜像里没有 du/mc）
du -sh /data/thanos/minio/thanos
# 块数
ls /data/thanos/minio/thanos | wc -l

# 更省事：直接查指标（2026-12-14 起有 minio job）
kubectl -n monitoring exec deploy/prometheus -c prometheus -- \
  wget -qO- --post-data='query=minio_cluster_usage_total_bytes' http://127.0.0.1:9090/api/v1/query
```

| 指标 | 含义 | 当前值 |
| --- | --- | --- |
| `minio_cluster_usage_total_bytes` | 桶内实际占用 | 3.85 GB |
| `minio_cluster_capacity_usable_free_bytes` | 剩余可写 | 22.3 GB |
| `minio_cluster_health_status` | 1 = 健康 | 1 |

> `minio-client`（mc）镜像只用于 `minio-init` 建桶 Job，MinIO 主容器本身没有 mc，别在 Pod 里找。

**注意**：磁盘写满会导致 compactor 失败、sidecar 上传报错，30 天数据静默断流。水位阈值 80%。

## 5. 降采样与保留

| 项 | 现状（compactor 实际参数） | 说明 |
| --- | --- | --- |
| 原始分辨率 | 30s（跟随 Prometheus `scrape_interval`） | `--retention.resolution-raw=30d` |
| 5 分钟降采样 | 开启 | `--retention.resolution-5m=90d` |
| 1 小时降采样 | 开启 | `--retention.resolution-1h=0d`（永久） |
| 一致性延迟 | 10m | `--consistency-delay=10m`，单上传者场景够用 |

调整保留（改 `36-thanos-compactor.yaml` 的 args 后重启）：

```yaml
- --retention.resolution-raw=30d
- --retention.resolution-5m=90d
- --retention.resolution-1h=0d      # 0d = 永久
```

**降采样的实际效果**：查 30 天范围时，Query 会优先用 5m 降采样块，扫描点数从"30 天 × 2880 点/天"降到 1/10，这是大范围看板能秒出的前提。

## 6. 自监控指标与看板

2026-12-14 前的状态：**22 个 job 里没有一条 thanos 指标**，sidecar 上传失败、compactor 熔断、store 加载为 0 全都只能靠人翻日志发现。

现在 5 个 job（`thanos-sidecar` / `-query` / `-store` / `-compactor` / `minio`）全抓，指标在各自 `--http-address=:10902` 的 `/metrics` 上。**四个组件拆成独立 job**，不共用一个带 `component` 标签的 job——`thanos_status` 自带 `component="compact"`（不是 compactor），覆盖会把它挤成 `exported_component`。

看板：Grafana → `Corp / 官方看板` → **Thanos / 长期存储与对象存储**（uid `thanos-storage`，47 个面板 / 6 节）。

| 分节 | 回答什么问题 |
| --- | --- |
| ① 数据流 | sidecar 还在上传吗？S3 读写有没有报错、快不快 |
| ② Compactor | 待办块积压吗？压缩失败了吗？熔断了吗 |
| ③ Store Gateway | 块加载了几个？索引缓存命中率够吗？查询慢在哪一层 |
| ④ Query | 并发打满了吗？连到几个 store |
| ⑤ MinIO | 桶多大、剩多少、S3 有被拒绝的请求吗 |
| ⑥ 资源 | 四个组件各自吃多少内存和 CPU |

最常用的三条即时查询：

```bash
P="kubectl -n monitoring exec deploy/prometheus -c prometheus -- wget -qO- --post-data"
# 1) 距上次成功写 S3（秒），正常 <7200
$P='query=time()-max(thanos_objstore_bucket_last_successful_upload_time{job="thanos-compactor"})' \
  http://127.0.0.1:9090/api/v1/query
# 2) store 加载的块数
$P='query=thanos_bucket_store_blocks_loaded' http://127.0.0.1:9090/api/v1/query
# 3) 索引缓存命中率（<0.8 说明 --index-cache-size 太小）
$P='query=sum(rate(thanos_store_index_cache_hits_total[5m]))/sum(rate(thanos_store_index_cache_requests_total[5m]))' \
  http://127.0.0.1:9090/api/v1/query
```

## 7. 四条 Thanos 告警（2026-12-14 新增）

都在 `observability-self` 组：

| 告警 | 触发条件 | 为什么加 |
| --- | --- | --- |
| `ThanosBucketUploadStalled` | compactor 视角 3h 无成功 S3 操作 | 30 天看板会悄悄变空白，且没有任何其它信号 |
| `ThanosCompactorHalted` | `thanos_compact_halted == 1` | 组件 up=1 但已停止一切工作，TargetDown 抓不到 |
| `ThanosCompactorFailing` | 1h 内压缩失败 >0 | 块合不上 → 查询扫的块数暴涨 |
| `ThanosStoreBlocksEmpty` | `blocks_loaded == 0` 持续 15m | 历史数据不可查，但 Pod 与 up 都正常 |

`up == 0` 的场景由通用规则 `TargetDown` 覆盖，没有重复添加。

## 8. 容量与水位

| 项 | 阈值 | 动作 |
| --- | --- | --- |
| MinIO 可用容量 | < 10 GiB | 缩保留期（先降 5m 的 90d）/ 扩盘 |
| compactor 内存 | 随块数增长（limit 1Gi） | 限制并发 `--compact.concurrency=1`（当前已是 1） |
| store 索引缓存命中率 | < 0.8 | 加大 `--index-cache-size`（当前 500MB） |
| 查询延迟 | > 10s | 看 §6 第 ③ 节，判断卡在 store 还是 query |

## 9. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 六项 |
| 每周 | 看桶增长曲线；`kubectl -n monitoring logs deploy/thanos-compactor --tail=100 \| grep -i error` |
| 每月 | 核对保留策略是否按预期删块（`thanos_compact_garbage_collected_blocks_total` 应缓慢增长） |
| 每季 | 演练"只靠 Thanos 查 30 天前数据"（验证降采样可用）；演练一次 compactor 停机恢复 |

## 10. 变更与回退

- 改参数：改 `manifests/monitoring/3x-thanos-*.yaml` → `kubectl apply -f` → 滚动重启（compactor 重启会中断当前合并，不影响已有数据）
- 改抓取：`30-prometheus.yaml` → `kubectl apply -f`，**不用重启**（2026-12-15 起 Pod 内有 `config-reloader` sidecar，每 15s 比对挂载文件 md5，变了自动 `POST /-/reload`，约 1 分钟生效）。细节见 [`prometheus-运维手册` §5](../../prometheus/10-运维/prometheus-运维手册.md)
- 回退：见 `05-回退/Thanos-回退.md`；最坏情况断开 Thanos，Grafana 数据源指回 Prometheus（只丢历史，最近 7 天还在）

## 11. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| Grafana 指标全空 | `curl thanos-query...:10902/-/ready` | query 挂了 / 数据源 uid 变了 |
| 只能查最近 3 天 | `thanos_bucket_store_blocks_loaded` | store 挂了或连不上 MinIO |
| 查 7 天前返回空、1 天前正常 | `ls /data/thanos/minio/thanos \| wc -l` | 那个时间段从未上传过（不是丢数据） |
| 磁盘涨得快 | `du -sh /data/thanos/minio` | compactor 没跑，旧块没删 |
| 查询超时 | 看板 ③ 的 get_all p95 | 块太多未合并，或索引缓存命中率低 |
| sidecar 日志 `bucket does not exist` | `kubectl -n monitoring get job minio-init` | 建桶 Job 失败，重跑它 |
| 上传一直失败但 MinIO 正常 | `minio_s3_requests_rejected_auth_total` | access_key/secret 与 objstore CM 不一致 |
