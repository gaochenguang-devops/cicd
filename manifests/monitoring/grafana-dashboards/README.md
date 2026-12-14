# Grafana 看板源（权威）

本目录是 `monitoring/grafana-dashboards` ConfigMap 的**唯一权威源**。Grafana Pod 以
`configMap: grafana-dashboards` 挂载到 `/var/lib/grafana/dashboards/`，由 provisioning
自动加载——**在 Grafana 界面里改完看板，重启就会回退成这里的内容**。

## 1. 当前 12 张看板

| 文件 | 看板标题 | 面板数 | 来源 |
|---|---|---|---|
| `home-overview.json` | 总览 / Home（全局筛选） | 20 | 自建 |
| `k8s-prod-overview.json` | Kubernetes / 集群总览 | 27 | 自建（原「生产总览」+ 社区 15757 的独有面板合并） |
| `13332-kube-state-metrics-v2.json` | kube-state-metrics-v2 | 42 | grafana.com #13332 |
| `1860-node-exporter-full.json` | Node Exporter Full | 112 | grafana.com #1860 |
| `app-red.json` | 业务 / RED 与 JVM | 14 | 自建 |
| `otel-service-map.json` | OpenTelemetry / 服务拓扑与链路 | 5 | 自建 |
| `istio-mesh.json` | Istio 服务网格总览 | 10 | 自建 |
| `ingress-dns.json` | 入口 / Ingress 与 DNS | 11 | 自建 |
| `13659-blackbox-http-prober.json` | Blackbox Exporter (HTTP prober) | 3 | grafana.com #13659 |
| `jenkins-ci.json` | Jenkins 流水线构建（CI 指标） | 8 | 自建 |
| `alerting-overview.json` | 告警 / Alerting 与可用性 | 12 | 自建 |
| `thanos-storage.json` | Thanos / 长期存储与对象存储 | 47 | 自建（2026-12-14 新增，6 节：数据流 / Compactor / Store / Query / MinIO / 资源） |

合计 311 个查询面板（原 264 + thanos-storage 的 47），2 个纯文本面板。

> 社区看板 `15757-kubernetes-views-global.json`（Kubernetes / Views / Global）已于
> 2026-12-14 合并进 `k8s-prod-overview.json` 并删除，**不要重新导入**。

## 2. 改了看板怎么落库（必读）

界面或 API 改完只是改了**内存里的对象**，必须回写本目录并重新 apply，否则
`kubectl rollout restart deploy/grafana` 之后改动全部消失。

```bash
# 1) 把 API 上的最新版拉回来写进本目录
#    （置 id=null、删 version，否则 apply 会当成"已存在"冲突）
# 2) 重建 ConfigMap 并 apply
kubectl -n monitoring create cm grafana-dashboards \
  --from-file=./grafana-dashboards/ --dry-run=client -o yaml > /tmp/cm-new.yaml
kubectl apply --server-side --force-conflicts -f /tmp/cm-new.yaml

# 3) 重启生效并确认看板数量
kubectl -n monitoring rollout restart deploy/grafana
kubectl -n monitoring rollout status deploy/grafana --timeout=200s
curl -sk -u "$GRAFANA_ADMIN_USER:$GRAFANA_ADMIN_PASS" \
  "$GRAFANA_URL/api/search?type=dash-db&limit=100" | python3 -c 'import sys,json;print(len(json.load(sys.stdin)))'
# 期望：12
```

**必须用 `--server-side --force-conflicts`**：整个 CM 约 380KB，普通 `kubectl apply`
会写 `kubectl.kubernetes.io/last-applied-configuration` 注解，超过 262144 字节上限，
报 `metadata.annotations: Too long`，CM 静默不更新（历史上踩过一次，导致 Grafana
重启后看板回退到旧版）。

不要用 `kubectl delete` 删单张看板——provisioned 看板会报
`400 provisioned dashboard cannot be deleted`，只能删 CM 里的 key。

## 3. 一键重建

```bash
bash apply.sh          # 在能 kubectl 到集群的机器上执行
```
