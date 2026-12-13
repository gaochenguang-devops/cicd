---
title: prometheus 对接
service: prometheus
type: interop
env: [all]
version: 2.55.1
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/monitoring/
---

# prometheus 对接

## 1 我在链路里的位置

**L5 指标采集中心。** 我主动抓所有人，然后把数据推给 Thanos、把告警推给 Alertmanager。

```
21 个 target ──pull──► Prometheus ──remote-write──► Thanos
                          │
                          └──rules──► Alertmanager
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 上游 | kubelet | 10250 `/metrics`、`/metrics/cadvisor` | 需 SA token |
| 上游 | kube-apiserver / coredns / ksm / node-exporter | 443 / 9153 / 8080 / 9100 | 集群基础指标 |
| 上游 | jenkins / argocd ×3 / keycloak / grafana / jaeger | 各自 metrics 端口 | 见 [监控与告警对接](../../../70-关联与对接/interop/07-config/监控与告警对接.md) |
| 上游 | istio-mesh / istiod / ingress-nginx | 15020 / 15014 / 10254 | 网格与入口 |
| 上游 | otel-collector / otel-spanmetrics | 8888 / 8890 | span 指标 |
| 上游 | blackbox-http | `/probe` | 站点探测 |
| 下游 | Thanos | remote-write / sidecar | 长期存储 |
| 下游 | Alertmanager | 9093 | 告警推送 |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 配置载体 | ConfigMap `prometheus-config` | **不是 Operator / 没有 ServiceMonitor** |
| 规则载体 | ConfigMap `prometheus-rules` | 改完 `/-/reload` |
| 数据目录 | hostPath `/data/monitoring/prometheus` | 不在 Longhorn，**无快照** |
| retention | 3d | 长期靠 Thanos |
| 入口 | `https://prometheus.corp.local`（Basic `monitoring`） | → `10.98.134.245:9090` |

## 4 关键配置

```yaml
# 加一个 target 的唯一正确位置
scrape_configs:
  - job_name: <name>
    metrics_path: /metrics
    static_configs:
      - targets: ['<svc>.<ns>.svc.cluster.local:<port>']
```

```bash
# 热加载（不重启，不丢数据）
kubectl -n monitoring exec deploy/prometheus -- wget -qO- --post-data='' http://localhost:9090/-/reload
```

## 5 自检

```bash
# ① 自己活着
kubectl -n monitoring exec deploy/prometheus -- wget -qO- http://localhost:9090/-/ready
# 看到什么算成功：Prometheus Server is Ready.

# ② 有多少 target UP
kubectl -n monitoring exec deploy/prometheus -- \
  wget -qO- 'http://localhost:9090/api/v1/targets?state=active' | grep -o '"health":"up"' | wc -l
# 看到什么算成功：数字接近 21（略少是正常的，有些 job 多 target）

# ③ 哪些 DOWN
kubectl -n monitoring exec deploy/prometheus -- \
  wget -qO- 'http://localhost:9090/api/v1/targets?state=active' | grep -o '"health":"down"'
# 看到什么算成功：无输出；有输出就按 TargetDown 手册查

# ④ 配置语法（改完必做）
kubectl -n monitoring exec deploy/prometheus -- promtool check config /etc/prometheus/prometheus.yml
# 看到什么算成功：SUCCESS: ... found

# ⑤ 规则语法
kubectl -n monitoring exec deploy/prometheus -- promtool check rules /etc/prometheus/rules/*.yml
# 看到什么算成功：SUCCESS

# ⑥ 告警是否在推
kubectl -n monitoring exec deploy/prometheus -- wget -qO- 'http://localhost:9090/api/v1/alerts' | head -c 120
# 看到什么算成功：返回 alerts 数组（空也正常）
```

## 6 相关

- [prometheus 说明](../01-guide/prometheus-说明.md)
- [告警规则体系](../07-config/告警规则体系.md)
- [TargetDown 排查手册](../06-runbook/TargetDown排查手册.md)
- [监控与告警对接](../../../70-关联与对接/interop/07-config/监控与告警对接.md)
- [thanos 对接](../../thanos/09-interop/thanos-对接.md)
