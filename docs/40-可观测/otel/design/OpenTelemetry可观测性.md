---
title: OpenTelemetry 基础设施可观测性
service: otel
type: design
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-11
---

# OpenTelemetry 基础设施可观测性

> 一句话：在原有 Prometheus（只有指标）之上加一层 OTel Collector，**一个 DaemonSet 同时产出主机指标、容器指标和全集群日志**，指标走原有 Prometheus 抓取链路，日志进新建的 Loki，Grafana 一个看板看全。应用侧以后接 OTLP 即可，不用再改采集端。

**落地时间**：2026-12-10
**环境**：`pxe-boot-test-1` / `192.168.200.12` / K8s v1.32.13 / 单节点 16C 31G
**新增组件**：OpenTelemetry Collector Contrib 0.160.0（DaemonSet）、Loki 3.2.1（单体 Deployment）
**复用组件**：Prometheus 2.55.1、Grafana 11.3.0（均未重启，只加了一个 job 和一个数据源）

---

## 1. 加之前缺什么

| 维度 | 改造前 | 改造后 |
| --- | --- | --- |
| 主机指标 | node-exporter 已覆盖 | 保留，OTel 另出 `system_*` 一份，标签更全（带 `cluster`/`host_name`） |
| 容器指标 | kube-state-metrics 只有**对象状态**，没有实际资源用量 | kubeletstats 直接读 kubelet summary API，出 `k8s_pod_cpu_time_seconds_total`、`k8s_pod_memory_working_set_bytes`，**能回答"哪个 Pod 吃内存"** |
| 日志 | 只能 `kubectl logs`，Pod 删了就没了，无检索、无聚合 | filelog 采全集群 `/var/log/pods`，进 Loki，Grafana 按命名空间/Pod 检索，可按时间回溯 72h |
| 链路 | 无 | 暂不建（无 trace 源也无 Tempo 后端），配置里留好 OTLP 接收口 |
| 应用接入方式 | 每个应用要单独埋 `/metrics` 并手改 Prometheus 配置 | 应用只要往 `otel-collector:4317` 发 OTLP，采集/转换/分流全在 Collector 侧做 |

一个具体对比：改造前想知道"哪个 Pod 占内存最多"，只能 `kubectl top pod` 看当下快照，看不了趋势；改造后一条 PromQL 出 Top10 并画成时间序列（见第 10 节）。

---

## 2. 最终架构

```
                          ┌──────────── 节点 192.168.200.12 ────────────┐
                          │                                             │
  /proc /sys  ──────────► │  hostmetrics     ┐                          │
  /hostfs (root_path)     │                  │                          │
                          │                  ├─► batch ─► prometheus     │
  kubelet :10250 ───────► │  kubeletstats    ┘            exporter :8889 │
  (127.0.0.1, hostNetwork)│                                    │        │
                          │                                    │        │
  /var/log/pods ────────► │  filelog ─► k8sattributes ─► otlphttp/loki  │
                          │                                    │        │
                          │  [otlp receiver 4317/4318 预留]     │        │
                          └────────────────────────────────────┼────────┘
                                                               │
              ┌────────────────────────────────────────────────┴──────┐
              │                                                        │
     Prometheus (pull, dns_sd, :8889)                        Loki :3100 /otlp
              │                                                        │
              └──────────────► Grafana 11.3.0 ◄────────────────────────┘
                       数据源 prom-main + loki-main
                       看板「OpenTelemetry / 基础设施」
```

要点：

- Collector 是 **DaemonSet + hostNetwork**，所以每个节点恰好一个实例，读本节点 `/proc`、`/var/log/pods`、`127.0.0.1:10250` 都是本机资源，不做跨节点转发。
- 指标**不推**给 Prometheus，而是自己在 `:8889` 暴露，Prometheus 主动来抓。原因见 4.1。
- 日志**推**给 Loki，因为 Loki 的 pull 模型对日志不成立（Loki 不主动去各节点取）。

---

## 3. 资源清单

| 对象 | 名称 | 关键配置 |
| --- | --- | --- |
| DaemonSet | `monitoring/otel-collector` | hostNetwork、`dnsPolicy: ClusterFirstWithHostNet`、`runAsUser: 0`、`tolerations: [{operator: Exists}]`（能上 master/带污点节点）、requests 100m/256Mi、limits 500m/512Mi |
| ConfigMap | `monitoring/otel-collector-config` | 见第 4 节管道 |
| Service | `otel-collector-headless` | `clusterIP: None`，给 Prometheus 的 dns_sd 用，端口 8889 |
| Service | `otel-collector` | ClusterIP，4317(gRPC)/4318(HTTP)，给应用接 OTLP 用 |
| SA/Role | `otel-collector` | nodes、nodes/stats、nodes/metrics、nodes/proxy（get/list/watch）+ pods/namespaces/endpoints + apps 四类 |
| PV/PVC | `loki-data-pv` / `monitoring/loki-data` | hostPath `/data/loki`、10Gi、`Retain`、`storageClassName: ""` + `volumeName` 显式绑定（本集群无 StorageClass，靠 capacity 匹配容易绑错） |
| Deployment | `monitoring/loki` | 单体模式、`grafana/loki:3.2.1`、requests 100m/256Mi、limits 1C/1Gi |
| ConfigMap | `monitoring/loki-config` | tsdb 索引 + filesystem 存储 + `retention_period: 72h` + compactor 清理 |

所有 12 个抓取 job 都通过 `relabel_configs` 统一带上了 `cluster: corp-single-node` 标签。这不是可选项——官方 Kubernetes 看板的 `job` 变量是按 `cluster` 过滤的，缺这个标签整个看板就空白，来龙去脉见第 8.2 节。

实测占用：Loki 运行 14 分钟后 `/data/loki` 占 **11 MB**，运行 30 分钟后 **31 MB**，Pod 内存约 180 MiB。按当前日志量（约 2 万行/5 分钟，Gateway 占大头）估算，72h 约 2~3 GB，10Gi 余量充足。

文件位置：

- `manifests/monitoring/60-otel-collector.yaml` — 上面 OTel 相关的全部对象（一个文件）
- `manifests/monitoring/61-loki.yaml` — Loki 的 PV/PVC/CM/Deploy/SVC
- `manifests/monitoring/30-prometheus.yaml` — 新增 `otel-collector` job
- `manifests/monitoring/51-grafana.yaml` — datasource CM 新增 `loki.yaml`
- `manifests/monitoring/dashboards/otel-infrastructure.json` — 7 面板看板
- `scripts/monitoring/620-deploy-otel.sh` / `621-verify-otel.sh` / `622-reload-otel.sh`

---

## 4. 三个设计决策（先看这里，别照别的教程改）

### 4.1 指标走 Prometheus 主动抓，不用 remote_write

OTel 官方最常见的写法是 `prometheusremotewrite` exporter 推给 Prometheus。**本环境做不了**：Prometheus 启动参数有 `--web.enable-lifecycle` 但没有 `--web.enable-remote-write-receiver`，开了就要改 Deployment 并重启整个监控栈（含 thanos-sidecar），风险不对等。

改成：Collector 用 `prometheus` exporter 在 `:8889` 自曝，Prometheus 加一个 job 主动抓。

```yaml
# 60-otel-collector.yaml 里
exporters:
  prometheus:
    endpoint: 0.0.0.0:8889
    resource_to_telemetry_conversion:
      enabled: true      # 把 cluster/host_name 变成每条指标的 label
```

```yaml
# 30-prometheus.yaml 新增的 job
- job_name: otel-collector
  scrape_interval: 30s
  honor_labels: true          # 样本自带 cluster，别让它被改名成 exported_cluster（见第 8.3 节）
  dns_sd_configs:
    - names: ['otel-collector-headless.monitoring.svc.cluster.local']
      type: A
      port: 8889
  relabel_configs:
    - target_label: cluster
      replacement: corp-single-node
```

好处有三个：

1. **零重启**，只多一个 job，出问题最多这个 job 红，不动其它 target（当时 21 个，现 39 个）；
2. 贴合现有 pull 模型，`up`/`scrape_duration` 这些元指标照常可用，告警规则写法不变；
3. 用 `dns_sd_configs` 而不是 `static_configs` —— headless Service 会为**每个节点**返回一条 A 记录，将来扩到 3 节点就自动变成 3 个 target，不用改配置。

### 4.2 日志后端自建 Loki 单体，不用官方 chart

官方 `loki` chart 默认要多副本 + 读写分离 + 对象存储 + StorageClass。这台机器**没有 StorageClass**（全是手工 hostPath PV + Retain），磁盘也只剩 23G，上 chart 就是给自己找麻烦。

手写单体配置：

```yaml
schema_config:
  configs:
    - from: 2024-01-01
      store: tsdb          # 3.x 推荐索引，比 boltdb-shipper 省内存
      object_store: filesystem
      schema: v13
storage_config:
  tsdb_shipper:
    active_index_directory: /loki/index
    cache_location: /loki/index_cache
  filesystem:
    directory: /loki/chunks
limits_config:
  retention_period: 72h
compactor:
  working_directory: /loki/compactor
  retention_enabled: true
  delete_request_store: filesystem
```

三个必须配对的点，少一个就不删数据：

- `limits_config.retention_period` 定保留期；
- `compactor.retention_enabled: true` 才会真删；
- `compactor.delete_request_store: filesystem` —— 3.x 起**必填**，不写启动直接报错。

### 4.3 traces 暂不建管道

基础设施本身（CPU/内存/磁盘/日志）没有 trace 语义，环境里也没有 Tempo/Jaeger 后端。硬上就是 `debug` exporter 刷屏。

所以只在配置里保留了 `otlp` receiver（4317/4318），没有配 traces pipeline。将来加 Tempo 只需要在 `service.pipelines` 里加一段：

```yaml
  traces:
    receivers: [otlp]
    processors: [batch]
    exporters: [otlp/tempo]     # 指向 tempo.monitoring.svc:4317
```

---

## 5. 部署步骤

### 5.1 一键部署

```bash
cd /root
bash gw-manifests/../scripts/monitoring/620-deploy-otel.sh
```

脚本做 7 件事，全部幂等，可重复跑：

1. 前置检查（kubectl 可用、命名空间存在、镜像能拉）；
2. 建 PV/PVC + Loki ConfigMap + Deployment + Service，等 rollout；
3. 建 OTel 的 SA/Role/CRB/ConfigMap/DaemonSet/两个 Service，`rollout restart` 保证读到最新 CM；
4. 给 `30-prometheus.yaml` 的 job 打补丁（幂等：已存在则跳过），**sleep 60 等 ConfigMap 卷同步**，再 `POST /-/reload`；
5. 渲染 Grafana 数据源 CM 里的密码占位，重启 Grafana；
6. 用 `create --dry-run | replace` 的方式推看板 CM（不能用 apply，见坑 6）；
7. 打印状态总览。

### 5.2 如果脚本跑完有项不对

按第 7 节的坑对照表查，或者直接跑 `622-reload-otel.sh` 重新走一遍"重启 + 等卷同步 + reload"。

### 5.3 验证

```bash
bash scripts/monitoring/621-verify-otel.sh
```

预期输出（本次实测，节选）：

```
=== 0. 时钟（数据没错但看板空，八成是这里） ===
  本机 UTC: 2026-12-10 05:46:41
  外网 UTC: 2026-12-10 05:46:41
  偏差    : 0s
  OK

=== 1. 工作负载 ===
loki-78c597fdd4-4dztl   1/1  Running  0  14m  10.244.150.39    pxe-boot-test-1
otel-collector-zp9bl    1/1  Running  0  8m   192.168.200.12   pxe-boot-test-1
loki-data   Bound   10Gi
11M  /data/loki

=== 2. Collector 自曝指标 ===
  暴露序列数: 2606
  指标族数量: 65

=== 3. Prometheus 抓取状态 ===
  http://192.168.200.12:8889/metrics   health=up   -

=== 4. 指标入库抽样 ===
  节点 CPU 时间序列数: 8
  Pod CPU 时间序列数:  69
  Pod 内存序列数:      69
  网络接口序列数:      4
--- 根分区使用率 ---
    64.0%

=== 5. Loki 日志 ===
  argocd, artifactory, dev-app, gateway, harbor, keycloak, kube-system,
  metallb-system, monitoring, openproject, staging-app, test-app
  最近 5 分钟日志条数:
    gateway      10726
    keycloak      1361
    artifactory   1047
    harbor         382
```

三个数字的含义：**2606** 说明采集管道通了（空配置只有 1~2 条自身指标）；**health=up** 说明 Prometheus 抓到了；**12 个命名空间**说明日志管道通了。

> 这三个数会随 Pod 数量上下浮动（10 分钟后再跑一次是 2632 条 / 70 个 Pod / 14 个命名空间）。判断标准是量级，不是精确值。

---

## 6. 七个坑（都是本次真实踩到的）

| # | 现象 | 原因 | 解法 |
| --- | --- | --- | --- |
| 1 | `'exporters' unknown type: "loki"` | `loki` exporter 在 0.160 已被移除 | 改用 `otlphttp/loki` 指向 Loki 的 `/otlp` 端点 |
| 2 | `unrecognized match_type: ''` | hostmetrics 的 network 排除规则强制要求 `match_type` | 显式写 `match_type: regexp` + 逐条正则 |
| 3 | kubeletstats 连 10250 报 `EOF` / `got bad TLS record` | Pod 网络到 kubelet 的 TLS 被拒（证书 SAN 不含 Pod IP） | DaemonSet 开 `hostNetwork: true`，endpoint 改 `https://127.0.0.1:10250` |
| 4 | `kubectl apply` 后 Pod 还是跑旧配置 | ConfigMap 变化不触发 DaemonSet 滚动 | `kubectl -n monitoring rollout restart ds/otel-collector` |
| 5 | reload 完 Prometheus 里还是没有 otel job | ConfigMap 卷同步有延迟（最长约 60s），reload 读到了旧文件 | reload 前 `sleep 60`，或先 `grep otel` 确认 CM 已更新 |
| 6 | `metadata.annotations: Too long: may not be more than 262144 bytes` | `apply` 会把整个对象写进 `last-applied-configuration` 注解，5 个看板合计 540KB | `kubectl create cm --dry-run=client -o yaml > f` 然后 `kubectl replace -f f`（replace 不写该注解） |
| 7 | 根分区使用率面板空白，但单查 `{mountpoint="/"}` 有数据 | `a{state="used"} / (a{state="used"} + a{state="free"})` 两侧标签集不一致（多了/少了 `state`），向量匹配失败 | 用 `sum without (state)` 把 `state` 抹掉再相除 |

几个坑的细节值得单独说：

**坑 3 是最费时的**。排查过程：从 Pod 里 `nc -z 192.168.200.12 10250` 通、宿主机 `curl -k` 返回 401（证书和 kubelet 都正常）、firewalld inactive、Pod 到 apiserver 6443 正常、`--anonymous-auth` 未显式配置。也就是说网络层通、认证层正常，**唯独 TLS 握手在 Pod 网络里失败**。根因是 kubelet 证书 SAN 里没有 Pod 网段地址，Pod 侧 SNI/证书校验对不上。改走 `127.0.0.1` 绕过这一层，一次成功。

代价要说清楚：hostNetwork 让 4317/4318/8888/8889 四个端口直接绑在 `192.168.200.12` 上，内网可达（已确认这四端口原本空闲，无冲突）。如果以后要收回，改成 `hostNetwork: false` 并给 kubelet 证书补 SAN。

**坑 1 有个意外收获**：换 `otlphttp/loki` 之后，Loki 3.x 的 OTLP ingest **会自动把 resource attributes 提升成 label**，不用额外配 `otlp_config`，实测直接就有了 `k8s_namespace_name`、`k8s_pod_name`、`k8s_container_name`、`k8s_deployment_name`、`service_name` 五个 label。这比走 `loki` exporter + `labels` 段落省事得多。

**坑 7 一半是测试方法的问题**。一开始以为是 PromQL 编码（`/` 没转义）、busybox wget 二次编码、label 值异常，试了三轮。最后用 `kubectl port-forward` + 宿主机 `curl --data-urlencode` 定位：单查 `{mountpoint="/"}` 返回 1 条，说明数据在、编码也对，就是除法对不齐标签。修正后实测根分区 **64.0%**、`/boot` 14.2%、`/var/lib/containerd` 24.7%、`/home` 2.0%。

---

## 7. 日常运维

### 7.1 改配置后怎么生效（最重要）

**这是最容易出错的环节**，三条命令记住：

```bash
# 改了 otel 采集/导出配置
kubectl -n monitoring rollout restart ds/otel-collector
kubectl -n monitoring rollout status ds/otel-collector

# 改了 loki 的 retention/存储配置
kubectl -n monitoring rollout restart deploy/loki

# 改了 prometheus.yml 的抓取 job
sleep 60    # 等 ConfigMap 同步进卷，不等就是白 reload
kubectl -n monitoring exec deploy/prometheus -c prometheus -- wget -qO- --post-data='' http://localhost:9090/-/reload
```

或者直接 `bash scripts/monitoring/622-reload-otel.sh`，它把三件事串起来并在最后自动跑一遍验收。

### 7.2 让一个应用接入（以后最常用的动作）

应用侧不用装 agent，只要满足两点：

1. 有 OTLP 出口（Java 用 `opentelemetry-javaagent`，Go/Python 用 SDK）；
2. 环境变量指向 Collector：

```yaml
env:
  - name: OTEL_EXPORTER_OTLP_ENDPOINT
    value: http://otel-collector.monitoring.svc.cluster.local:4318   # gRPC 用 4317
  - name: OTEL_RESOURCE_ATTRIBUTES
    value: service.name=my-app,deployment.environment=dev
  - name: OTEL_METRICS_EXPORTER
    value: otlp
  - name: OTEL_LOGS_EXPORTER
    value: otlp
```

注意 Collector 现在的 `service.pipelines` 里 **metrics 的来源只有 hostmetrics/kubeletstats**，没有 `otlp`。要让应用指标进来，需要在 metrics pipeline 的 receivers 里加 `otlp`：

```yaml
  metrics:
    receivers: [hostmetrics, kubeletstats, otlp]
```

加完记得 `rollout restart`。日志侧不用改，`otlp` receiver 已经在 logs pipeline 里了。

### 7.3 调日志保留期

改 `61-loki.yaml` 里 `limits_config.retention_period`（现值 `72h`），重启 Loki。调大要注意磁盘：当前 `/` 剩 23G，日志量约 1.2 万行/5 分钟 ≈ 日均 350 万行，压测口径 1 万行约 150KB，**日均约 500MB**，7 天约 3.5GB。超过 7 天建议先把 PV 扩到 30Gi 再改。

### 7.4 多节点扩容

理论上**不用改任何配置**：

- DaemonSet 自动在新节点起一个 Collector；
- headless Service 自动多一条 A 记录，`dns_sd_configs` 自动多一个 target；
- 每个 Collector 只采本节点，指标带 `k8s_node_name` 天然区分。

唯一要确认的是新节点的 `/data/loki` —— Loki 是单体单副本，**只跑在一个节点上**，扩节点不影响它，但 Loki 自己成了单点。要多副本就得换对象存储，那是另一个课题。

### 7.5 回滚

```bash
kubectl -n monitoring delete ds otel-collector
kubectl -n monitoring delete deploy loki
kubectl -n monitoring delete svc loki otel-collector otel-collector-headless
kubectl -n monitoring delete cm otel-collector-config loki-config
kubectl -n monitoring delete pvc loki-data
kubectl delete pv loki-data-pv
```

再手工把 `30-prometheus.yaml` 里的 otel job 和 `51-grafana.yaml` 里的 loki 数据源去掉并 reload。PV 是 `Retain`，删 PVC 不会删 `/data/loki` 的数据，确认不要了再 `rm -rf /data/loki`。

---

## 8. 故障复盘：Grafana 看板全空（2026-12-10 实录）

**现象**：OpenTelemetry 部署完成后，Grafana 里所有看板（包括早就存在的 node-exporter、k8s_views_global）全部空白。但底层明明有数据：Collector `/metrics` 出 2606 条、Prometheus `count(system_cpu_time_seconds_total)`=8、Loki 有日志。

这不是 OTel 的问题，是**两个独立的老问题**叠在一起，被这次验收暴露出来。

### 8.1 根因一：系统时钟慢 36.5 小时（决定性）

```bash
$ chronyc tracking
System time     : 131439.500000000 seconds slow of NTP time   # 慢了 36.5 小时
$ timedatectl | grep synchronized
System clock synchronized: no
```

因果链：

1. Collector / node-exporter 用**本机时钟**给样本打时间戳 → 全部落在 `2026-12-08 17:0x`；
2. 浏览器用**真实时间**（`2026-12-10 05:4x`）发起 `from=now-1h` 查询；
3. 查询窗口里一条样本都没有 → 图空白。

用同一份 Loki 数据验证，一秒就能确认：

| 查询窗口 | 结果 |
| --- | --- |
| 服务器时间附近（12-08 16:37~17:07） | **25166 条** |
| 真实时间附近（12-10 05:08~05:38） | **0 条** |

**为什么 chrony 跑了却没纠偏**：`/etc/chrony.conf` 里是 `makestep 1.0 3`，只允许开机后**前 3 次**时间更新时做大幅跳变，之后只能缓慢 slew（最大 1/8 速率）。36.5 小时的偏差靠 slew 要跑好几天，所以时钟一直停在错误时间上，同时 NTP 显示"源正常、offset 极小"——极具迷惑性。

修复：

```bash
chronyc makestep          # 立即跳变（返回 200 OK）
hwclock --systohc         # 写回 RTC，防止重启又回退
date -u                   # 确认已与真实时间一致
```

跳变 36.5 小时属于"大动作"，跳之前先确认了三件事，跳之后立刻复查：

| 检查项 | 跳变前 | 跳变后 |
| --- | --- | --- |
| apiserver / kubelet / etcd 证书 | notBefore `Nov 25`，notAfter `Nov 25 2027` | 仍在有效期内 |
| `kubectl get --raw=/readyz` | passed | `ok` |
| 节点与 Pod | 69 Running | 69 Running，0 重启 |
| 证书握手 | `curl -k https://127.0.0.1:6443/healthz` | `ok` |

### 8.2 根因二：官方看板的 cluster 变量取不到值

时钟修好后，自己的 otel 看板立刻出数，但**首页 `k8s_views_global` 仍空**。它的变量是链式的：

```
cluster = label_values(kube_node_info, cluster)
job     = label_values(node_cpu_seconds_total{cluster="$cluster"}, job)
```

而实测：

```bash
$ node_cpu_seconds_total 的 cluster 标签
cluster='<无此标签>'  job='node-exporter'  count=64     # 标准指标根本没有 cluster
```

全集群唯一带 `cluster` 标签的是 Keycloak 的 `vendor_jgroups_*`（`cluster="ISPN"`，Infinispan 集群名，89 条）。于是 cluster 变量只能取到 `ISPN` / `corp-single-node` 两个"假值"，选哪个都匹配不到 `node_cpu_seconds_total` → `job` 变量为空 → 面板查询被拼成 `job="()"`（Grafana 日志实锤）→ 必然空白。

修复：给全部 12 个 job 加统一的集群标签。

```yaml
        relabel_configs:
          - target_label: cluster
            replacement: corp-single-node
```

Keycloak 那个 `cluster="ISPN"` 还要单独处理，否则它会作为 `exported_cluster` 继续污染维度：

```yaml
      - job_name: keycloak
        metric_relabel_configs:
          - regex: exported_cluster
            action: labeldrop
```

修完后 `label_values(node_cpu_seconds_total{cluster="corp-single-node"}, job)` 返回 `["node-exporter"]`，首页恢复正常。

### 8.3 副作用：OTel 指标出现双份序列

加完 cluster relabel 又冒出个新问题：OTel 的指标**样本本身**就带 `cluster`（`resource_to_telemetry_conversion` 转出来的），与 target 标签同名，被 Prometheus 重命名成 `exported_cluster`。结果同一条指标存在两份序列：

```
{cluster="corp-single-node", ...}                            ← target 标签
{cluster="corp-single-node", exported_cluster="corp-single-node", ...}  ← 被改名的样本标签
count(k8s_pod_memory_working_set_bytes) = 138                 ← 本该是 69
```

面板会画双线、stat 会显示两个值。修复是给这个 job 开 `honor_labels: true`，让样本标签优先：

```yaml
      - job_name: otel-collector
        honor_labels: true
```

改完等 5 分钟（旧序列从查询窗口过期），`count` 回到 69，双线消失。

### 8.4 排查顺序（已封装成 `623-diagnose-no-data.sh`）

以后再遇到"看板没数据"，按这个顺序走，每层都有明确结论：

| 层 | 查什么 | 判定 |
| --- | --- | --- |
| 0 | 本机 UTC 与外网 HTTP Date 的偏差 | > 60s 就是时钟问题，先修时钟 |
| 1 | 两个数据源 `/health` | 非 OK 查 url/网络 |
| 2 | `/api/v1/targets` 的 up 数 | 掉了看 `lastError` |
| 3 | `count(指标)` + 最新样本距今 | > 300s 说明采集停了或时钟错 |
| 4 | `label_values(...)` 能否返回值 | 空就是看板变量问题（本次根因二） |
| 5 | 面板 PromQL 直接实测 | 有值但图空 → 时间范围/面板配置 |

### 8.5 善后与预防

- **36 小时数据空洞**：`12-08 17:10 ~ 12-10 05:39` 之间没有样本（时钟错期间的数据带错误时间戳，已无法与正常时间轴对齐），这段时间的历史曲线会断开，属正常。
- **浏览器要重新登录**：时间跳变会让按旧时间签发的会话 token 失效，`Ctrl+F5` 强刷后重登一次即可。
- **旧序列过渡**：改标签后旧序列（无 cluster / 带 exported_cluster）在 5 分钟查询窗口内仍可见，等 5 分钟自然消失，不用手工删。
- **预防**：`621-verify-otel.sh` 已加第 0 段时钟检查（比对 baidu 的 `Date` 头，偏差超 60s 直接 FAIL）；`623` 可随时一键排查六层。

## 9. 已知限制

| 限制 | 影响 | 规避 |
| --- | --- | --- |
| filelog 配了 `start_at: end` | 只采**新增**日志，不回溯历史（首启避免灌入几十 GB） | 想补历史临时改 `start_at: beginning` 并限定 `include` 路径 |
| hostNetwork 暴露 4317/4318/8888/8889 | 内网任意主机可直连 Collector | 需要收紧就改 pod 网络并给 kubelet 证书补 SAN |
| Loki 单副本 + hostPath | 节点挂了日志不可用，且数据绑死在这台机器 | 生产态换 MinIO/S3 后端 + 多副本 |
| 保留期 72h | 超过 3 天的日志查不到 | 按 7.3 调整并同步扩 PV |
| Collector 的 3 条 deprecation warn | `resource_to_telemetry_conversion` → `resource_constant_labels`、`k8sattributes` → `k8s_attributes`、`hostmetrics` → `host_metrics` | 只是 warn，当前功能正常；升到未来版本时一起改 |
| Grafana 每次重启重装 `grafana-lokiexplore-app` | 启动慢约 30s | 与本次无关（Grafana 无 PVC），要给 Grafana 加 PV 才能根治 |

---

## 10. 查询速查

全部实测有数据，可直接粘到 Grafana Explore 或 Prometheus。

```promql
# 节点 CPU 使用率（%）
100 * (1 - sum(rate(system_cpu_time_seconds_total{state="idle"}[5m]))
          / sum(rate(system_cpu_time_seconds_total[5m])))

# 节点内存使用率（%）—— 走 kubeletstats 口径，和 free -m 略有差异
100 * k8s_node_memory_usage_bytes
    / (k8s_node_memory_usage_bytes + k8s_node_memory_available_bytes)

# 根分区使用率（%）—— 注意 sum without (state)，否则返回空
100 * sum without (state) (system_filesystem_usage_bytes{state="used",mountpoint="/"})
    / sum without (state) (system_filesystem_usage_bytes{state=~"used|free",mountpoint="/"})

# Pod CPU Top10（cores）
topk(10, sum by (k8s_namespace_name, k8s_pod_name) (rate(k8s_pod_cpu_time_seconds_total[5m])))

# Pod 内存 Top10（bytes）
topk(10, sum by (k8s_namespace_name, k8s_pod_name) (k8s_pod_memory_working_set_bytes))

# 磁盘 IO（bytes/s，按设备）
sum by (device) (rate(system_disk_io_bytes_total[5m]))
```

```logql
# 各命名空间日志量（5 分钟）
sum by (k8s_namespace_name) (count_over_time({k8s_namespace_name=~".+"}[5m]))

# 某命名空间的错误日志
{k8s_namespace_name="argocd"} |~ "(?i)error|fail"

# 某个 Pod 的最近日志
{k8s_pod_name="otel-collector-zp9bl"}
```

本次实测节点侧数据：节点 CPU **5.93%**、节点内存 **64.37%**、根分区 **64.0%**；Pod CPU Top3 为 kube-apiserver 0.0232 cores、otel-collector 0.0158、calico-node 0.0151；Pod 内存 Top3 为 artifactory 2.62GB、sonarqube 2.50GB、openproject-web 1.33GB。

> 一个反直觉点：`k8s_node_memory_usage_bytes` 算出来的 64.37% 比 `free -m` 的 used 值高，因为 kubelet 的口径把 cache 也算进 working set。做容量判断时以这个口径为准更保守。

---

## 11. 相关文档

- `docs/04-可观测与告警/可观测性.md` — Prometheus/Alertmanager/Grafana 基线（39 target）
- `docs/04-可观测与告警/告警接入.md` — 12 组 69 条规则（本文写作时为 27 条 6 组），本次未新增告警规则，可基于第 9 节表达式自行扩展
- `docs/04-可观测与告警/Prometheus改造Thanos长期存储.md` — 长期存储侧，OTel 指标同样会经 sidecar 进 MinIO