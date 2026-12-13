---
title: Thanos 使用手册
service: thanos
type: usage
env: [dev, test, prod]
version: 0.36.1
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/monitoring/
---

# Thanos 使用手册

> 只解决一个问题：**「这个指标上个月是多少」查不出来时怎么办**。

## 1. 开始之前

```bash
kubectl -n monitoring get pod | grep -E 'thanos'
curl -sk https://thanos.corp.local/-/healthy          # 应返回 OK
curl -sk https://thanos.corp.local/api/v1/stores | jq -r '.[] | "\(.name)\t\(.lastCheck)\t\(.labelSets)"'
```

**判据**：`/stores` 里至少有 **2 个** store（Query 自己 + Prometheus sidecar）。只有 1 个说明 sidecar 没连上。

## 2. 第一次上手：确认 Thanos 真的能查到历史（5 分钟）

### 第 1 步：看接入的 store

```bash
curl -sk https://thanos.corp.local/api/v1/stores | jq -r '.[] | {name, minTime, maxTime, lastCheck}'
```

**看到什么**：

```json
{"name":"sidecar","minTime":"2026-12-01T00:00:00Z","maxTime":"2026-12-13T08:00:00Z","lastCheck":"..."}
```

**判据**：`minTime` 越早，说明历史越长。`maxTime` 应该是「几分钟前」。

### 第 2 步：用同一个 PromQL 分别查两个源

```bash
# Prometheus（近 3 天）
curl -sk --get https://prometheus.corp.local/api/v1/query \
  --data-urlencode 'query=up{job="node-exporter"}' | jq '.data.result | length'

# Thanos（全历史）
curl -sk --get https://thanos.corp.local/api/v1/query \
  --data-urlencode 'query=up{job="node-exporter"}' | jq '.data.result | length'
```

**判据**：两个数字应该接近（Thanos 可能多几条已下线实例）。

### 第 3 步：查一个「Prometheus 查不到」的时间点

```bash
T=$(date -d '5 days ago' +%s)
curl -sk --get https://thanos.corp.local/api/v1/query \
  --data-urlencode 'query=node_load1' --data-urlencode "time=$T" | jq -r '.data.result[].value[1]'
```

**判据**：有数值返回。同一查询打到 Prometheus 会返回空（超过 3 天保留）。

**这就是 Thanos 存在的意义**——这一条命令能跑通，说明整条链路是好的。

### 第 4 步：在 Grafana 里确认数据源

Grafana → `Connections → Data sources` → `Thanos`。

| 字段 | 正确值 |
|---|---|
| URL | `http://thanos-query.monitoring.svc:10902`（集群内） |
| Access | Server (default) |
| Prometheus type | Prometheus |

点 `Save & test` → 应显示 `Data source is working`。

**注意**：如果填 `https://thanos.corp.local`，Grafana Pod 里要能解析并信任证书，否则报 `x509`。集群内优先用 Service 名 + http。

## 3. 日常任务

### 任务 A：在 Grafana 里按时间自动选源

Grafana 的 dashboard 可以配「变量数据源」，也可以直接给面板指定。最实用的是**在一个面板里同时挂两个源做对比**：

```
Panel A: datasource=Prometheus, range=now-3d..now     （实时）
Panel B: datasource=Thanos,     range=now-90d..now    （趋势）
```

**为什么不全用 Thanos**：Thanos 查近 1 小时的数据要走 sidecar StoreAPI，比直连 Prometheus 慢 3~5 倍，且新样本可能有几秒延迟。

### 任务 B：手动确认数据块上传了

```bash
kubectl -n monitoring exec prometheus-0 -c thanos-sidecar -- ls -lh /prometheus/thanos
kubectl -n monitoring logs prometheus-0 -c thanos-sidecar --tail=30 | grep -i upload
```

**成功标志**：日志里有 `uploaded block ... to bucket` 或 `no meta file, skip`（还没到 2h 周期）。

**上传周期是 2 小时**：Prometheus 的 block 默认 2h 一个，sidecar 只在 block 完成后才传。所以「刚部署完看不到历史」是正常的。

### 任务 C：加一个新的 Store 源（未来扩 Prometheus 时）

在 Query 的启动参数里加 `--store=<新 sidecar 地址>`：

```bash
kubectl -n monitoring get deploy thanos-query -o yaml > /tmp/tq.yaml
# 在 args 里加： - --store=dnssrv+_grpc._tcp.prometheus-2.monitoring.svc.cluster.local
kubectl -n monitoring apply -f /tmp/tq.yaml
kubectl -n monitoring rollout status deploy/thanos-query
```

**验证**：

```bash
curl -sk https://thanos.corp.local/api/v1/stores | jq 'length'
```

**判据**：数量 +1。

### 任务 D：查询超时 / 返回 `context deadline exceeded`

```bash
# 加大 query 的 timeout
kubectl -n monitoring get deploy thanos-query -o yaml | grep -A2 'query.timeout'
```

处理顺序：

1. 缩小查询范围（先查 7 天，不要一次查 90 天）
2. 用 `rate[5m]` 而不是 `rate[30s]`（数据点少一个数量级）
3. 加 `--query.timeout=2m`
4. 真需要长跨度 → 上 compactor 做降采样

### 任务 E：`/stores` 里 sidecar 不在

```bash
kubectl -n monitoring get pod prometheus-0 -o jsonpath='{.spec.containers[*].name}'; echo
kubectl -n monitoring logs prometheus-0 -c thanos-sidecar --tail=50
```

**三个常见原因**：

| 原因 | 证据 | 修法 |
|---|---|---|
| sidecar 容器没注入 | 容器列表里没有 `thanos-sidecar` | 改 StatefulSet 模板 |
| `--grpc-address` 冲突 | 日志 `bind: address already in use` | 换 10901 端口 |
| Query 的 `--store` 写错 | Query 日志 `connection refused` | 改成 `prometheus-0.thanos-sidecar...` 或 `dnssrv+` |

### 任务 F：磁盘不够，清老块

**先确认哪些块没被引用**：

```bash
kubectl -n monitoring exec prometheus-0 -c thanos-sidecar -- \
  thanos tools bucket ls --objstore.config-file=/etc/thanos/bucket.yaml | head -20
```

**删 90 天前的块**（用 retention 工具，别手 rm）：

```bash
kubectl -n monitoring exec prometheus-0 -c thanos-sidecar -- \
  thanos tools bucket retention --objstore.config-file=/etc/thanos/bucket.yaml \
  --retention.resolution-raw=90d --retention.resolution-5m=180d --retention.resolution-1h=365d
```

**注意**：手 `rm` 块目录会让 `thanos.shipper.json` 与 bucket 不一致，Query 报 `unexpected file size`。

## 4. 权限与角色

同 Prometheus：靠 gateway 的 Basic Auth，`monitoring` / `GATEWAY_BASIC_PASS`。

**Grafana 侧用 Service 名直连**，不带认证。

## 5. 三条红线

1. **不要给 Thanos 挂可写的数据源当主查询源**。Grafana 的告警/注释都写在数据源上，写进只读的 Thanos 会静默失败。
2. **不要手删 `thanos.shipper.json`**。它是「哪些块已上传」的账本，删了会重新上传全部块，浪费带宽还可能卡住。
3. **不要把 `--store` 指向 Prometheus 的 9090**。要指 sidecar 的 **10901（gRPC）**，指 9090 会连得上但查不到（协议不同）。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| `/stores` 只有 1 个 | `logs -c thanos-sidecar` | sidecar 未起 |
| 查历史全空 | `api/v1/stores` 的 `minTime` | 块还没上传 |
| `x509 certificate` | 换 `http://` + Service 名 | TLS 未信任 |
| 查询 timeout | 缩范围 / 加 timeout | 跨度过大 |
| 和 Prometheus 数值差很多 | 看 `step` 是否一致 | 降采样粒度不同 |

改造过程与实测见 [`02-install/Prometheus改造Thanos长期存储.md`](../02-install/Prometheus改造Thanos长期存储.md)。
