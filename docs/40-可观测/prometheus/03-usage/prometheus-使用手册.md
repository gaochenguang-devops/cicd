---
title: Prometheus 使用手册
service: prometheus
type: usage
env: [dev, test, prod]
version: 2.55.1
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/monitoring/
---

# Prometheus 使用手册

> 三条主线：**查一个指标**、**加一个抓取目标**、**改一条告警规则**。

## 1. 开始之前

```bash
kubectl -n monitoring get pod | grep -E 'prometheus|thanos|alertmanager'
curl -sk -o /dev/null -w '%{http_code}\n' https://prometheus.corp.local/-/ready    # 200
```

**判据**：`/-/ready` 返回 200（内容 `Prometheus Server is Ready.`）。

**最有用的一条命令**（后面反复用）：

```bash
curl -sk --get https://prometheus.corp.local/api/v1/query \
  --data-urlencode 'query=up' | jq -r '.data.result[] | "\(.metric.job)\t\(.value[1])"' | sort
```

**看到什么**：每个 job 一行，`1` 是活着、`0` 是抓不到。**排任何「图是空的」问题，都先跑这条。**

## 2. 第一次上手：从「图空了」查到根因（6 分钟）

### 第 1 步：确认 Prometheus 自己在跑

```bash
curl -sk https://prometheus.corp.local/api/v1/query?query=up | jq '.data.result | length'
```

**看到什么**：一个数字，比如 `62`。表示有 62 个 target。返回 `0` 说明 Prometheus 没抓到任何东西。

### 第 2 步：找 DOWN 的 target

```bash
curl -sk --get https://prometheus.corp.local/api/v1/query \
  --data-urlencode 'query=up == 0' \
  | jq -r '.data.result[] | "\(.metric.job)\t\(.metric.instance)\t\(.metric.namespace // "-")"'
```

**输出示例**：

```
istio-mesh	10.244.150.40:15020	argocd
```

**判据**：能定位到 `job + instance + namespace`。这就是告警里那个 `10.244.150.40:15020` 的来源。

### 第 3 步：判断是「端点没了」还是「端口不通」

```bash
# 端点还在不在（Pod 是否 Running）
kubectl -n argocd get pod -o wide | head

# 端口是什么
kubectl -n argocd get pod -o jsonpath='{.items[0].spec.containers[*].ports[*].containerPort}'; echo
```

**判据**：Pod Running 但 `up=0` → 端口/路径不对（或 sidecar 没起）；Pod 不在 → 目标本身就是死地址（ServiceMonitor 残留）。

### 第 4 步：在 `/targets` 页面看错误原因

浏览器打开 `https://prometheus.corp.local/targets` → 找红色那个 → 展开。

**看到什么**（关键字段 `Error`）：

| Error 内容 | 含义 |
|---|---|
| `connection refused` | 端口没监听 / Pod 已死 |
| `context deadline exceeded` | 网络不通 / 太慢 |
| `404` | `/metrics` 路径不对 |
| `403` | 需要认证 |
| `no such host` | DNS 解析失败 |

**这一步能直接定性**，比猜快得多。

## 3. 日常任务

### 任务 A：写一个 PromQL 查 QPS

```bash
curl -sk --get https://prometheus.corp.local/api/v1/query \
  --data-urlencode 'query=sum(rate(istio_requests_total{destination_workload="maven-demo"}[5m])) by (response_code)' \
  | jq -r '.data.result[] | "\(.metric.response_code)\t\(.value[1])"'
```

**常用模板**：

| 想要 | PromQL |
|---|---|
| 请求速率 | `sum(rate(istio_requests_total[5m])) by (destination_workload)` |
| 5xx 比例 | `sum(rate(istio_requests_total{response_code=~"5.."}[5m])) / sum(rate(istio_requests_total[5m]))` |
| P99 延迟 | `histogram_quantile(0.99, sum(rate(istio_request_duration_milliseconds_bucket[5m])) by (le))` |
| 容器 CPU | `sum(rate(container_cpu_usage_seconds_total{namespace="prod-app"}[5m])) by (pod)` |
| 容器内存 | `sum(container_memory_working_set_bytes{namespace="prod-app"}) by (pod)` |
| 磁盘使用率 | `100 - (node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"} * 100)` |
| inode 使用率 | `100 - (node_filesystem_files_free{mountpoint="/"} / node_filesystem_files{mountpoint="/"} * 100)` |
| 重启次数 | `increase(kube_pod_container_status_restarts_total[1h]) > 0` |

**注意 `rate` 的窗口**：窗口要 ≥ 4 倍抓取间隔。30s 抓取用 `[2m]` 起步，用 `[1m]` 会因样本不足返回空。

### 任务 B：加一个新的抓取目标（静态配置）

```bash
# ① 看现有配置
kubectl -n monitoring get cm prometheus-config -o yaml | sed -n '/scrape_configs/,/^kind/p' | head -50

# ② 改（在 scrape_configs 下加一段）
kubectl -n monitoring get cm prometheus-config -o yaml > /tmp/pc.yaml
# 编辑 /tmp/pc.yaml，加入：
#   - job_name: my-app
#     metrics_path: /metrics
#     static_configs:
#       - targets: ['my-app.prod-app.svc:8080']
kubectl -n monitoring apply -f /tmp/pc.yaml
```

### 任务 C：让配置生效（reload，不重启）

```bash
curl -sk -X POST https://prometheus.corp.local/-/reload -o /dev/null -w '%{http_code}\n'
```

**成功标志**：`200`。配置中有语法错误会返回 `400`，且**旧配置继续生效**（不会挂）。

**验配置语法**（改之前先查）：

```bash
kubectl -n monitoring exec prometheus-0 -c prometheus -- promtool check config /etc/prometheus/prometheus.yml
```

**为什么用 reload 不用重启**：重启会清空内存里的近期样本、短暂中断抓取，reload 是无损的。

### 任务 D：加/改一条告警规则

```bash
kubectl -n monitoring get cm prometheus-rules -o yaml > /tmp/rules.yaml
# 编辑，加一条：
#   - alert: MyHighErrorRate
#     expr: sum(rate(istio_requests_total{response_code=~"5.."}[5m])) by (destination_workload) > 1
#     for: 5m
#     labels: {severity: warning}
#     annotations: {summary: "{{ $labels.destination_workload }} 5xx 过高"}
kubectl -n monitoring apply -f /tmp/rules.yaml
curl -sk -X POST https://prometheus.corp.local/-/reload
```

**验证规则已加载**：

```bash
curl -sk https://prometheus.corp.local/api/v1/rules | jq -r '.data.groups[].rules[] | select(.type=="alerting") | .name' | grep MyHigh
```

**判据**：能查到规则名。查不到就是 reload 没成功或 YAML 缩进错了。

### 任务 E：看某条告警现在什么状态

```bash
curl -sk https://prometheus.corp.local/api/v1/alerts \
  | jq -r '.data.alerts[] | "\(.labels.alertname)\t\(.state)\t\(.activeAt)"'
```

**三态**：

| 状态 | 含义 |
|---|---|
| `inactive` | 没命中（不显示） |
| `pending` | 命中了但没满 `for` 时长 |
| `firing` | 已发往 Alertmanager |

**「看着有告警但看不到详情」的常见原因**：`pending` 状态不推 Alertmanager，只在 Prometheus 页面显示；Alertmanager 里查不到是正常的。

### 任务 F：手工删掉一条不需要的告警

```bash
kubectl -n monitoring get cm prometheus-rules -o yaml > /tmp/rules.yaml
# 删除对应 - alert: 整段（注意保持 YAML 缩进）
kubectl -n monitoring apply -f /tmp/rules.yaml
curl -sk -X POST https://prometheus.corp.local/-/reload
```

**注意**：只删规则不够——如果 `TargetDown` 是因为某个 target 已经不存在（服务下线了），还要删对应的 `ServiceMonitor`/`PodMonitor`，否则 target 一直 DOWN、告警一直触发。

```bash
kubectl get servicemonitor -A | grep -i <已下线服务>
kubectl -n <ns> delete servicemonitor <name>
```

### 任务 G：磁盘涨得快

```bash
kubectl -n monitoring exec prometheus-0 -c prometheus -- du -sh /prometheus
curl -sk https://prometheus.corp.local/api/v1/status/tsdb | jq '{seriesCountByMetricName: [.data.seriesCountByMetricName[0:5][]]}'
```

**两个处理方向**：

1. 降基数：找出 series 最多的指标，加 `metric_relabel_configs` 丢掉高基数标签
2. 缩短保留：`--storage.tsdb.retention.time=3d`（当前值），长期数据靠 Thanos

## 4. 权限与角色

Prometheus 本身**没有认证**，靠 gateway 的 Basic Auth 挡：

| 谁 | 怎么访问 |
|---|---|
| 运维 | `https://prometheus.corp.local` + `monitoring` / `GATEWAY_BASIC_PASS` |
| Grafana | 内网直连 `http://prometheus.monitoring.svc:9090`（无认证） |

**红线**：不要把 Prometheus 端口用 NodePort 暴露出去，等于把全量指标公开。

## 5. 三条红线

1. **不要把 `reload` 和 `apply` 的顺序搞反**。先 `apply` 再 `reload`；反了等于没改，而你会以为改了。
2. **不要在 `scrape_configs` 里加会失败的 target**。一个永远 DOWN 的 target 会持续触发 `TargetDown`，把真正的告警淹没。服务下线时要同时清 target 和规则。
3. **不要把 `retention` 调太长**。hostPath 是单盘，3d 已经用掉几十 GB；调到 30d 会直接把节点磁盘写满，连带 K8s 一起挂。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| `/-/ready` 不是 200 | `kubectl -n monitoring logs prometheus-0 -c prometheus --tail=50` | WAL 损坏 / 配置错 |
| reload 返回 400 | `promtool check config` | YAML 语法 |
| 查询返回空但图上有 | `--data-urlencode` 少了 | `{}` 被 shell 吃了 |
| 告警一直 firing | `api/v1/alerts` 看 `activeAt` | 条件没恢复 |
| `TargetDown` 反复 | 见 TargetDown 手册 | 见下 |
| Grafana 无数据 | `api/v1/query?query=up` | 源指错 / 时间范围 |

`TargetDown` 的完整排查路径（含 istio-mesh、argocd 两类真实案例）见 [`06-runbook/TargetDown排查手册.md`](../06-runbook/TargetDown排查手册.md)，告警规则写法见 [`07-config/告警规则体系.md`](../07-config/告警规则体系.md)。
