---
title: TargetDown 排查手册（istio-mesh 抓不到 15020）
service: prometheus
type: runbook
env: [dev, test, prod]
version: 2.55.1
status: active
owner: Morning
updated: 2026-12-13
---

# TargetDown 排查手册（istio-mesh 抓不到 15020）

> 症状固定一句话：Alertmanager 报 `TargetDown (critical)`，摘要「抓取目标 istio-mesh 掉线：`10.x.x.x:15020`」，说明里还提示你去 `get ep`、看 Pod 是否 Running。
>
> **这条告警里最误导人的一点**：Pod 往往是 `Running`、甚至 `2/2 Ready`，去宿主机 `curl 10.x.x.x:15020/stats/prometheus` 还返回 200 —— 但 Prometheus 就是 `context deadline exceeded`。原因是 NetworkPolicy 只拦 Pod 间流量，**不拦宿主机/节点上的流量**。

## 1. 先分清「哪个 Pod」

`10.244.x.x` 是 Pod IP，不是节点 IP。每次告警的 IP 通常都不一样，因为它是「某一个带 Envoy sidecar 的 Pod」。

```bash
kubectl get pods -A -o json | python3 -c '
import json,sys
ip="10.244.150.40"          # 换成告警里的 IP
for p in json.load(sys.stdin)["items"]:
    if p["status"].get("podIP")==ip:
        print(p["metadata"]["namespace"], p["metadata"]["name"], p["status"]["phase"])
        print("containers:", [c["name"] for c in p["spec"]["containers"]])'
```

看到容器列表里有 `istio-proxy`，就说明这个 Pod 被注入了 sidecar，`15020`（`/stats/prometheus`）是它暴露的 Envoy 指标口。

## 2. 两个必查点

### 2.1 Prometheus 侧的真实错误

```bash
kubectl -n monitoring exec deploy/prometheus -- \
  wget -qO- 'http://localhost:9090/api/v1/targets?state=active' | python3 -c '
import json,sys
for t in json.load(sys.stdin)["data"]["activeTargets"]:
    if ":15020" in t["scrapeUrl"]:
        print(t["health"], t["scrapeUrl"], t.get("lastError","")[:80])'
```

- `context deadline exceeded` / `i/o timeout`：包被丢了 → 99% 是 NetworkPolicy；
- `connection refused`：Pod 里没有 Envoy 在听，或端口不对 → 查 sidecar 是否真的起来了；
- `404`：抓错路径（应该是 `/stats/prometheus`）。

### 2.2 这个 Pod 被哪条 NetworkPolicy 选中

```bash
kubectl -n <ns> get networkpolicy -o yaml | grep -A6 'podSelector'
# 只看某一个组件：
kubectl -n argocd get networkpolicy argocd-repo-server-network-policy -o yaml
```

Kubernetes 的语义是**并集**：Pod 被 N 条策略选中时，只要**任意一条**允许该流量就放行；如果所有被选中的策略都没写 15020，包就被丢。所以「加一条策略」是安全的修法，不会覆盖 Helm 自带的那条。

## 3. 两类根因（本环境都遇到过）

### 3.1 图表自带的 NetworkPolicy 只放通业务端口

- **kiali**（2026-12 上旬）：`istio-system/kiali` 只放通 20001 / 9090 → 15020/15090 被拒。
- **argocd**（2026-12-13）：`argocd/argocd-repo-server-network-policy` 只放通 8081（argocd 内部）和 8084（任意命名空间）→ 15020 被拒。

修法：新增一条并集策略，只放通监控端口。已落位的两份：

| 文件 | 作用 |
|---|---|
| `manifests/istio/kiali-mesh-metrics-policy.yaml` | 放通 `istio-system` 内 kiali 的 15020/15090/15021（来源：monitoring、istio-system） |
| `manifests/istio/argocd-mesh-metrics-policy.yaml` | 放通 argocd 七个组件的 15020/15090/15021（来源：monitoring、istio-system） |

⚠️ **`podSelector` 不要图省事写成 `{}`**。空 selector 会选中命名空间里所有 Pod；对**本来没有 NetworkPolicy** 的 Pod（如 `argocd-zh-proxy`），这一下就从「不受限」变成「只允许 15020/15090/15021」，业务端口直接 502。正确做法是逐个列 `app.kubernetes.io/name`，且只列那些**本来就有 NetworkPolicy** 的组件。

### 3.2 Pod 被驱逐/重建后「突然」长出 sidecar

这是这次 argocd 告警的真正触发链，很多人会以为是「上次没修好」：

```
节点 / 盘用到 89%（57G/64G，剩 7.1G）
  → kubelet 触发 ephemeral-storage 驱逐（阈值 6.3G，当时只剩 6.2G）
    → argocd-repo-server 旧 Pod(10.244.150.37) 被 Evicted
      → Deployment 拉起新 Pod(10.244.150.40)
        → 命名空间带 istio-injection=enabled，新 Pod 首次被注入 istio-proxy（2/2）
          → 新 Pod 开始监听 15020
            → 撞上 chart 自带 NetworkPolicy（只放 8081/8084）
              → Prometheus 抓 15020 超时 → TargetDown
```

关键点：**旧 Pod 是 18 天前建的，那时还没开注入**，所以一直没 sidecar、也就没这个告警。任何「注入了 sidecar 的命名空间」里，Pod 每重启一次就多一个潜在 target。

查证命令：

```bash
kubectl -n argocd get pod <evicted-pod> -o json | python3 -c '
import json,sys;d=json.load(sys.stdin)
print(d["status"].get("phase"), d["status"].get("reason"))'
# Failed Evicted
```

```bash
df -h /                     # 看是不是磁盘触发的
kubectl -n argocd get events --sort-by=.lastTimestamp | grep -i repo-server | tail
```

### 3.3 抓取超时：目标一直活着，up 却在 0/1 之间抖

**症状**：`NodeExporterDown`（或任何 `*Down`）反复 firing → resolved，间隔几分钟一轮；
`kubectl get pod` 显示 `RESTARTS 0`、`AGE` 好几天；`curl` 直接打目标端口返回 200。

**判据三连**（在 Prometheus 里查，不要猜）：

```promql
# ① 抓取耗时是不是贴着 scrape_timeout（默认 10s）
max_over_time(scrape_duration_seconds{job="node-exporter"}[6h])

# ② 6h 内真实失败了几次（不是 up 序列缺失，是真的 0）
count_over_time((up{job="node-exporter"} == 0)[6h:30s])

# ③ 容器是不是被 CPU 限流（用量很低但节流率很高 = 限流过紧）
rate(container_cpu_cfs_throttled_periods_total{namespace="monitoring",container="node-exporter"}[5m])
  / rate(container_cpu_cfs_periods_total{namespace="monitoring",container="node-exporter"}[5m])
```

本环境 2026-12-17 的实测值：① 10.07s（正好等于超时）② 6h 内 14 次
③ 节流率 90%（CPU 用量只有 0.018 核）。三者同时成立，就是**限流过紧导致抓取超时**，和网络、Pod 健康无关。

**为什么 node-exporter 这么贵**：本机 1011 个进程，`--collector.processes` 逐个读 `/host/proc`
要 538 ms，`--collector.systemd` 走 D-Bus 要 410 ms，全量 `/metrics` 约 1.9 s。
30 s 周期突发式吃 2 s CPU，`limits.cpu: 300m` 下 CFS 每 100 ms 就把它掐一次，
墙钟被拉过 10 s 的 `scrape_timeout`，于是这一轮 `up=0`、下一轮又恢复。

**为什么 `ContainerCPUThrottledHigh` 没报**：那条规则带「实际用量 > 0.2 核」的守卫
（为了避免 cron/短突发容器误报），而 node-exporter 是「用 20 毫核但 93% 时间被卡」，
正好落在守卫的盲区里。这类容器只能靠上面的判据③手工发现。

**修法**（已落地）：`limits.cpu` 300m → 1，`requests.cpu` 50m → 200m；
全局 `scrape_timeout: 10s` 不动，只给 node-exporter 这个 job 单独放宽到 `15s`。改完 5 分钟实测：
抓取耗时 avg 2.75 s → **1.05 s**、max 10.07 s → **4.33 s**、节流率 93% → **16.7%**、`up=1` 无失败。

## 4. 一次性把同类风险全查出来

`scripts/observability/audit-sidecar-scrape.py`：遍历所有带 `istio-proxy` 的 Running Pod，按并集语义判断「被选中的策略里有没有放通 15020」，输出有风险的清单。

```bash
python3 scripts/observability/audit-sidecar-scrape.py
```

2026-12-13 修完后的输出：

```
已放通: 2   无策略(不受限): 12   有风险: 0
```

含义：
- **已放通 2**：kiali、argocd-repo-server（有策略且已放通）；
- **无策略 12**：otel-demo / dev-app / prod-app / cattle-fleet-system / fleet-default 等，没有 NetworkPolicy 就没人拦，抓取不受影响 —— 但反过来也说明**这些命名空间没有任何网络隔离**，是安全侧的待办，不是监控问题。

## 5. 修完怎么验收

```bash
# ① target 变 up，且抓取耗时正常（个位数毫秒）
kubectl -n monitoring exec deploy/prometheus -- \
  wget -qO- 'http://localhost:9090/api/v1/targets?state=active' | grep -o '"health":"[a-z]*"' | sort | uniq -c

# ② up 指标为 1
kubectl -n monitoring exec deploy/prometheus -- wget -qO- \
  'http://localhost:9090/api/v1/query?query=up{job="istio-mesh",namespace="argocd"}'

# ③ 两个地方都不再有 TargetDown
kubectl -n monitoring exec deploy/prometheus  -- wget -qO- http://localhost:9090/api/v1/alerts
kubectl -n monitoring exec deploy/alertmanager -- wget -qO- http://localhost:9093/api/v2/alerts
```

本次实测结果：`health=up`、`lastScrapeDuration=0.009s`、`up=1`，Prometheus 与 Alertmanager 里 TargetDown 均为 0 条（剩下 4 条是无关的 `PodNotReady` ×2、`NodeDiskUsageHigh` ×2）。

## 6. 预防清单

1. 任何**开了 sidecar 注入**又要加 NetworkPolicy 的命名空间，策略里必须写上 15020/15090/15021 的放通（来源 `monitoring` + `istio-system`），否则第一次 Pod 重建就会告警。
2. 不需要 mesh 的命名空间（如 argocd、gitlab、monitoring 自身）**别开注入**。真要彻底解决 argocd 这个问题，可以把 `istio-injection` 标签去掉，滚动重启后 sidecar 消失、15020 也就不存在 —— 代价是一次重启，好处是不用维护策略。当前选择保留 mesh + 加策略，避免重启。
3. 关注 `/` 的可用空间。这次驱逐的根因是 89% 使用率（阈值 ~10%），不是 NetworkPolicy 本身。磁盘一紧张，任意 Pod 都可能被驱逐，然后「随机」长出新的 target。
4. 告警里带的 IP 只是线索，**永远先按 IP 反查 Pod**，不要拿上次的结论套这次。

## 7. 一张速查表

| 现象 | 大概是什么 | 先看哪里 |
|---|---|---|
| `context deadline exceeded` + Pod Running | NetworkPolicy 丢包 | 该 Pod 被哪些策略选中、有没有 15020 |
| `connection refused` | 没有 Envoy 监听 | `kubectl -n <ns> get pod -o jsonpath` 看容器列表 |
| 告警 IP 每次都不一样 | Pod 反复重建 | `get events` 看 Evicted/OOMKilled；`df -h /` |
| 宿主机 curl 200 但 Prometheus 抓不到 | 宿主机流量不过 NetworkPolicy（正常现象） | 别在宿主机验证，用 target 接口 |
| Pod 一直 Running、`up` 却反复 0/1 | 抓取耗时贴 `scrape_timeout`，容器 CPU 限流过紧 | `max_over_time(scrape_duration_seconds[6h])` + 节流率（§3.3） |