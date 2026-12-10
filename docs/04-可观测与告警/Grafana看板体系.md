# Grafana 看板体系：从"有数据"到"能值班"

> 本文记录 2026-12-10 那次看板整理：为什么原来的看板一半是 No data、补了哪些采集、现在 12 个看板各自负责什么。
> 环境：单节点 K8s v1.32.13（16 核）、Prometheus + Grafana 11.3、Istio 1.31.5、Tempo/Loki/Jaeger。

## 0. 先看结论

整理前的真实状态：**8 个看板，其中 1 个（kube-state-metrics-v2）有 30 个面板在 Grafana 11 里直接报 "Panel plugin not found"，
另外十几个面板因为采集缺失永远显示 No data。**

也就是说，问题不在面板画得少，而在**底下没有数据**。所以这次按"先补采集、再谈面板"的顺序做。

整理后：**12 个看板，采集 42 个 target（仅 2 个历史遗留 down），面板查询逐条验过有数据。**

| 看板 | uid | 定位 | 值班时用在哪 |
|---|---|---|---|
| Kubernetes / 生产总览 | `k8s-prod-overview` | **新建**。红绿灯 + 控制面 + 节点 + 容器 + 稳定性 | 每天第一眼看这个 |
| 入口 / Ingress 与 DNS | `ingress-dns` | **新建**。入口 QPS、证书到期、CoreDNS、黑盒拨测 | 用户报"打不开"时看 |
| 业务 / RED 与 JVM | `app-red` | **新建**。三语言微服务 QPS/错误率/P95、链路 span、JVM | 业务方说"慢了"时看 |
| 告警 / Alerting 与可用性 | `alerting-overview` | **新建**。当前告警明细、通知链路健康度、30 天可用率 | 收到告警后看 |
| OpenTelemetry / 服务拓扑与链路 | `otel-service-map` | 服务调用关系、span 速率、服务间失败 | 排查跨服务问题时看 |
| OpenTelemetry / 基础设施 | `otel-infra` | OTel Collector 视角的节点与 Pod | 对比 cAdvisor 数据时看 |
| Istio 服务网格总览 | `istio-mesh-overview` | 成功率、mTLS 占比、xDS 推送、证书 | 网格侧异常时看 |
| Jenkins 流水线构建 | `jenkins-ci` | 构建结果、健康分、队列、阶段耗时 | 流水线失败时看 |
| kube-state-metrics-v2 | `garysdevil-...` | **已修复**。Deployment/StatefulSet/Job/PVC 对象状态 | 查"副本数不对"时看 |
| Node Exporter Full | `rYdddlPWk` | 社区标准模板，124 面板 | 查磁盘/网络细节时看 |
| Kubernetes / Views / Global | `k8s_views_global` | 社区模板，命名空间维度 | 看多命名空间分布时看 |
| Blackbox Exporter | `NEzutrbMk` | 原始探测详情 | 深挖单站点时看 |

## 1. 为什么一半面板是空的：采集缺口清单

诊断方法：拉 Prometheus 的 `__name__` 全量列表，跟所有看板的 expr 比对，再看 `count(指标)` 是否为 0。

结论是 5 类指标**根本没被抓**：

| 缺的 | 后果 | 影响的面板 |
|---|---|---|
| kubelet / cAdvisor | 没有 `container_cpu_usage_seconds_total`、`container_network_*` | 所有容器 CPU/网络面板 |
| kube-apiserver | 没有 `apiserver_request_*` | 控制面全部 |
| CoreDNS（9153） | 没有 `coredns_dns_*` | DNS 面板 |
| Alertmanager（9093） | 没有 `alertmanager_alerts` | 告警面板 |
| ingress-nginx（10254） | 只有 `go_*`，没有 nginx 指标 | 入口面板 |

> 注意：`container_memory_working_set_bytes` 那时候**是有数据的（119 条）**，容易误判成"cAdvisor 正常"。
> 实际它来自 OTel Collector 的 `kubeletstats` receiver 转出来的，只有内存没有 CPU —— 这种"部分有数据"比完全没有更难发现。

### 1.1 补 kubelet / cAdvisor（收益最大的一步）

`manifests/monitoring/30-prometheus.yaml` 里加两个 job：

```yaml
- job_name: kubelet
  scheme: https
  metrics_path: /metrics
  tls_config:
    insecure_skip_verify: true        # kubelet 用的是自签证书
  authorization:
    credentials_file: /var/run/secrets/kubernetes.io/serviceaccount/token
  static_configs:
    - targets: ['192.168.200.12:10250']

- job_name: kubelet-cadvisor
  scheme: https
  metrics_path: /metrics/cadvisor
  scrape_timeout: 25s                 # 默认 10s 会截断，cAdvisor 响应慢
  tls_config:
    insecure_skip_verify: true
  authorization:
    credentials_file: /var/run/secrets/kubernetes.io/serviceaccount/token
  static_configs:
    - targets: ['192.168.200.12:10250']
  metric_relabel_configs:
    - source_labels: [__name__]
      regex: 'container_(spec|tasks_state|memory_failcnt|memory_max_usage_bytes|memory_swap|memory_hierarchy|memory_userfault|last_seen|start_time_seconds|blkio|perf|hugetlb|health|start_time).*'
      action: drop
```

三个坑：

1. **必须新建 ClusterRole。** 原来的 Prometheus 只有 ServiceAccount，没有任何 RBAC 规则：

   ```yaml
   apiVersion: rbac.authorization.k8s.io/v1
   kind: ClusterRole
   metadata:
     name: prometheus-scrape
   rules:
     - apiGroups: ['']
       resources: [nodes, nodes/metrics, nodes/proxy, services, endpoints, pods, namespaces, configmaps]
       verbs: [get, list, watch]
     - nonResourceURLs: [/metrics, /metrics/cadvisor, /metrics/resource, /healthz]
       verbs: [get]
   ```

   **不要给 secrets** —— 一个谁都能查的组件不该拿着全集群凭据。

2. **`scrape_timeout` 必须调大。** cAdvisor 一次返回几万条序列，默认 10s 会 timeout 报 `context deadline exceeded`，表现是 target up 但数据断断续续。

3. **必须 `metric_relabel_configs` 裁剪。** 不裁的话单节点一次就能灌进 20 万序列。裁完实测：

   ```
   container_cpu_usage_seconds_total          334
   container_network_receive_bytes_total     1182
   container_oom_events_total                 334
   prometheus_tsdb_head_series              181577
   ```

   Prometheus 内存 534Mi，单节点可以接受。**如果节点上容器数翻倍，这块要重新评估。**

### 1.2 补 apiserver（不用碰静态 Pod）

走集群内部的 `kubernetes.default.svc:443`，不用改 kube-apiserver 的启动参数：

```yaml
- job_name: kube-apiserver
  scheme: https
  metrics_path: /metrics
  tls_config:
    insecure_skip_verify: true
  authorization:
    credentials_file: /var/run/secrets/kubernetes.io/serviceaccount/token
  static_configs:
    - targets: ['kubernetes.default.svc.cluster.local:443']
```

实测 `apiserver_request_total` 1253 条、`apiserver_request_duration_seconds_bucket` 25272 条。

**但 etcd / scheduler / controller-manager 抓不到**：kubeadm 默认把它们绑在 `127.0.0.1`，Pod 内访问不到。
要抓必须改 `/etc/kubernetes/manifests/*.yaml` 的 `--bind-address=0.0.0.0`，会让控制面重启，本轮没做。

### 1.3 补 CoreDNS 和 Alertmanager

这两条最简单，一个 static target 就完事：

```yaml
- job_name: coredns
  static_configs:
    - targets: ['kube-dns.kube-system.svc.cluster.local:9153']

- job_name: alertmanager
  static_configs:
    - targets: ['alertmanager.monitoring.svc.cluster.local:9093']
```

CoreDNS 的 9153 是 metrics 端口，`kube-dns` Service 上本来就暴露着，直接能用。

### 1.4 ingress-nginx：必须改启动参数

这个坑最隐蔽。10254 端口是通的、`/metrics` 也有响应，但**只有 `go_*` 和 `process_*`，一条 nginx 指标都没有**。

而且即使打了 HTTP 请求进去也没有 —— 不是懒加载的问题。

解决：给 controller 加 `--enable-metrics=true` 再重启。

```bash
kubectl -n ingress-nginx patch deploy ingress-nginx-controller --type json \
  -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--enable-metrics=true"}]'
kubectl -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=120s
```

重启后立刻出现 23 种指标（重启会中断入口约 5 秒，这个代价要提前知道）。

还要给 Service 开一个 metrics 端口，否则 Prometheus 抓不到：

```bash
kubectl -n ingress-nginx patch svc ingress-nginx-controller --type json \
  -p '[{"op":"add","path":"/spec/ports/-","value":{"name":"metrics","port":10254,"protocol":"TCP","targetPort":10254}}]'
```

**但拿到了也不是全套**。这个变体没有 `nginx_ingress_controller_requests`（按 host/status 的请求计数，要靠 Lua 打点），所以**入口的错误率拿不到**，只能从 blackbox + Istio 侧迂回。

实际能用的：

| 指标 | 用途 |
|---|---|
| `nginx_ingress_controller_nginx_process_requests_total` | 入口总 QPS |
| `nginx_ingress_controller_nginx_process_connections` | 活跃连接数 |
| `nginx_ingress_controller_config_last_reload_successful` | 配置重载成败（改 ingress 规则后必看） |
| `nginx_ingress_controller_ssl_certificate_info` | 证书信息 |

## 2. 修 kube-state-metrics-v2 的 30 个坏面板

这个看板是 grafana.com 上的第三方模板（`13332-kube-state-metrics-v2.json`），从 Grafana 8 时代来的，有两个问题：

**问题一：面板类型被删了。** `singlestat` 在 Grafana 9 就标记废弃、11 里彻底移除；`table-old` 同理。
打开看板满屏 "Panel plugin not found: singlestat"。

**问题二：指标名是 kube-state-metrics 1.x 的。** 2.x 里这些全改了：

| 旧（1.x） | 新（2.x） |
|---|---|
| `kube_pod_container_resource_requests_cpu_cores` | `kube_pod_container_resource_requests{resource="cpu"}` |
| `kube_pod_container_resource_requests_memory_bytes` | `kube_pod_container_resource_requests{resource="memory"}` |
| `kube_hpa_status_current_replicas` | `kube_horizontalpodautoscaler_status_current_replicas` |
| `kube_hpa_spec_max_replicas` | `kube_horizontalpodautoscaler_spec_max_replicas` |
| `kube_hpa_labels` | `kube_horizontalpodautoscaler_labels` |

修法不是手工点 30 个面板，而是脚本批量改 JSON 再写回 ConfigMap：

```python
if p.get("type") == "singlestat":
    p["type"] = "stat"
    p.pop("format", None); p.pop("sparkline", None); p.pop("colorValue", None)
    p["fieldConfig"] = {"defaults": {"unit": unit, "color": {"mode": "thresholds"},
                                     "thresholds": {"mode": "absolute", "steps": steps}},
                        "overrides": []}
    p["options"] = {"reduceOptions": {"calcs": ["lastNotNull"]},
                    "colorMode": "background", "graphMode": "area", "textMode": "auto"}
elif p.get("type") == "table-old":
    p["type"] = "table"
```

实测转换结果：**singlestat → stat 24 个、table-old → table 6 个、指标名替换 8 处**。

> 转换完 Grafana 不会立刻变。ConfigMap 卷同步本身要 1 分钟左右，再加 provisioning 的
> `updateIntervalSeconds: 30`，**实际等了约 110 秒**。45 秒时查还是旧面板，别急着改代码。

修完抽查：

```
Deployment 副本数序列        75
StatefulSet ready 序列         4
PVC 容量序列                  17
HPA 序列                       0   ← 集群里确实没有 HPA 对象，空是正常的
```

## 3. 新看板的设计取舍

### 3.1 为什么"集群总览"第一屏是红绿灯

值班时最常问的三个问题：**集群活着吗？有 Pod 挂了吗？有没有正在报警？**
所以第一行四个 stat，配色只有绿/橙/红：

| 面板 | 查询 | 什么时候变红 |
|---|---|---|
| 节点就绪 | `sum(kube_node_status_condition{condition="Ready",status="true"})` | 单节点集群掉到 0 = 全站不可用 |
| 异常 Pod | `sum(kube_pod_status_phase{phase=~"Pending\|Failed\|Unknown"} == 1) or vector(0)` | ≥5 个 |
| 1h 重启 | `sum(increase(kube_pod_container_status_restarts_total[1h]))` | ≥10 次 |
| 正在告警 | `sum(ALERTS{alertstate="firing"})` | ≥5 条 |

**`or vector(0)` 不能省。** 没有异常 Pod 时 `sum(...) == 1` 返回空结果，Grafana 的 stat 面板会显示 "No data" 而不是 "0"。
值班的人看到 No data 会以为监控坏了，实际是"一切正常"——这种歧义必须消掉。

### 3.2 控制面看三个数就够

apiserver 有上百个指标，但值班只看三个：

1. **QPS by verb**：`sum by (verb) (rate(apiserver_request_total[5m]))`
   —— WATCH 长期占大头是正常的（各组件都在 watch 资源）。
2. **P99 延迟 by resource**：`histogram_quantile(0.99, sum by (le, resource) (rate(apiserver_request_duration_seconds_bucket{verb!~"WATCH|CONNECT"}[5m])))`
   —— 必须排除 WATCH 和 CONNECT，否则 P99 会被长连接拉到几百秒，图完全没法看。
3. **5xx 比例**：>1% 就是控制面故障，先看 etcd。

### 3.3 容器资源用 cAdvisor，不用 kube-state-metrics

`kube_pod_container_resource_requests` 说的是"声明要多少"，`container_cpu_usage_seconds_total` 说的是"实际用了多少"。
看板里两个都要：**前者判断调度水位（会不会 Pending），后者判断实际负载（会不会浪费或超卖）。**

还有一条最容易被忽略的：**CPU 节流**

```
sum by (namespace, pod) (rate(container_cpu_cfs_throttled_seconds_total{container!=""}[5m]))
```

实测 51 条序列有值 —— 说明有一批 Pod 的 requests 给小了，CPU 被 cgroup 掐着用。
这类问题在监控上看 CPU 使用率永远是 60%，但业务就是慢，不加这个面板根本查不出来。

### 3.4 证书到期放在"入口"看板而不是"告警"看板

`probe_ssl_earliest_cert_expiry` 有 14 个站点，用表格按剩余天数着色（<7 天红、<30 天橙）：

```
(min by (instance) (probe_ssl_earliest_cert_expiry) - time()) / 86400
```

这是生产上最容易翻车的地方 —— 证书过期时浏览器直接红屏，比 5xx 还难看，而且往往是周末。

### 3.5 业务看板用 Istio destination 视角

`reporter="destination"` 是服务端统计，比 `source` 侧准（source 侧受客户端超时、重试影响会偏高）。

三个 RED 指标：

```
QPS:   sum by (destination_workload) (rate(istio_requests_total{reporter="destination"}[5m]))
错误率: 100 * 5xx / clamp_min(总数, 0.001)
P95:   histogram_quantile(0.95, sum by (le, destination_workload) (rate(istio_request_duration_milliseconds_bucket{reporter="destination"}[5m])))
```

`clamp_min(..., 0.001)` 是防 0 除，不加的话没流量时整个面板会消失。

### 3.6 告警看板的重点是"投递链路"

真正危险的场景不是"没有告警"，而是**"告警触发了但没送到人手里"**。所以除了告警列表，还挂了：

```
sum by (integration) (rate(alertmanager_notifications_failed_total[5m]))
sum by (integration) (rate(alertmanager_notifications_total[5m]))
histogram_quantile(0.9, sum by (le, integration) (rate(alertmanager_notification_latency_seconds_bucket[5m])))
```

实测 13 条 integration 序列，失败数当前为 0。

## 4. 操作手册

### 4.1 看板怎么进 Grafana

看板全部走 ConfigMap provisioning，不手工在 UI 里建：

```bash
cd C:\Users\morning\Desktop\cicd
kubectl -n monitoring create cm grafana-dashboards \
  --from-file=manifests/monitoring/dashboards/ --save-config=false --dry-run=client -o yaml \
  | kubectl -n monitoring replace -f -
```

> `--save-config=false` 是硬要求。这个 CM 里 `1860-node-exporter-full.json` 就有 362629 字节，
> 加上 last-applied-configuration 注解直接超过 262144 上限，replace 会报 invalid。

改单个看板时用"取现有 CM → 改 data key → replace"，脚本里记得 pop 掉 `annotations` 和 `managedFields`。

等 30~60 秒（卷同步 + provisioning 周期），Grafana 里就会出现。

### 4.2 怎么确认看板不是空的

不要用眼睛扫，逐条跑查询看有没有结果：

```bash
P=http://10.98.134.245:9090
curl -s --get "$P/api/v1/query" --data-urlencode 'query=count(container_cpu_usage_seconds_total)' \
  | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"]["result"][0]["value"][1])'
```

返回 0 就是没有数据。逐个看板跑一遍太慢，实际做法是先跑一遍 `__name__` 全量列表跟 expr 比对（见第 1 节），
再对新增 job 的指标逐个 `count()`，最后看第 6 节的验收清单。

### 4.3 加完 job 一定要重启 Prometheus

```
kubectl -n monitoring rollout restart deploy/prometheus
kubectl -n monitoring rollout status deploy/prometheus --timeout=180s
```

`POST /-/reload` 对 ConfigMap 挂载的方式不起作用（卷同步没完成时读到的是旧文件）。

## 5. 已知限制（都是环境决定的，不是忘了配）

| 限制 | 原因 | 想解决要做什么 |
|---|---|---|
| etcd / kube-scheduler / controller-manager 无指标 | kubeadm 默认绑 127.0.0.1 | 改 `/etc/kubernetes/manifests/*.yaml` 的 `--bind-address`，控制面会重启 |
| 入口错误率（按状态码）缺失 | 这个 ingress-nginx 变体没有 Lua 打点的 `nginx_ingress_controller_requests` | 换官方 chart 或者用 Istio Gateway 替代 |
| order-service 没有 JVM 指标 | Java 服务只接了 OTel agent，没开 JMX exporter | 加 `-javaagent:jmx_prometheus_javaagent`，或启用 OTel 的 JMX receiver |
| PSI（pressure）指标全空 | 内核没启用 `/proc/pressure`（容器内不存在） | 内核开 `CONFIG_PSI` 并挂载 `/proc/pressure` |
| HPA 行全空 | 集群里确实没有 HPA 对象 | 加一个 HPA 就有数据了，不用改配置 |
| mysql-ha-agent 2 个 target down | 那个 MySQL 高可用 demo 的 namespace 已删除，抓取配置还留着 | 从 `30-prometheus.yaml` 删掉这两个 target |

## 6. 验收清单

```bash
# 1. 采集全绿（除已知的 mysql-ha-agent）
kubectl -n monitoring exec deploy/prometheus -c prometheus -- \
  wget -qO- http://localhost:9090/api/v1/targets | grep -o '"health":"down"' | wc -l
# 预期：2

# 2. 关键指标有数据
for m in container_cpu_usage_seconds_total apiserver_request_total coredns_dns_responses_total \
         alertmanager_alerts nginx_ingress_controller_config_last_reload_successful; do
  echo -n "$m: "
  curl -s --get "http://10.98.134.245:9090/api/v1/query" --data-urlencode "query=count($m)" \
    | python3 -c 'import json,sys;print(json.load(sys.stdin)["data"]["result"][0]["value"][1])'
done
# 预期：全部 > 0

# 3. 没有废弃面板类型
kubectl -n monitoring get cm grafana-dashboards -o json \
  | grep -c '"singlestat"'
# 预期：0

# 4. 看板数量
# Grafana → Dashboards，应为 12 个
```

---

**一句话总结**：这次真正值钱的不是新画了 4 个看板，而是发现并补上了 5 类采集缺口 ——
`container_cpu_usage_seconds_total` 从 0 变成 334 条这一件事，就让原来十几个"摆设面板"变成了能用的东西。