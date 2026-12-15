---
title: Prometheus 运维手册
service: prometheus
type: ops
env: [dev, test, prod]
version: v2.55.1
status: active
owner: Morning
updated: 2026-12-15
paths: manifests/monitoring/
---

# Prometheus 运维手册

> 指标的唯一采集与告警引擎：**48 个抓取目标全 up、75 条 rules（71 告警 + 4 recording）/ 13 组**。它挂了不会让业务中断，但你会立刻失去所有告警能力，而且 Grafana 的指标图全部断在挂掉的那一刻。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| 抓取配置（scrape_configs）、规则（rules） | 各 exporter 自身是否正常（那是被监控方） |
| TSDB 存储与保留期（3 天） | 长期存储（Thanos） |
| 告警规则与 for 时长 | 告警怎么发出去（Alertmanager） |
| 与 Thanos 的 remote-write | 看板（Grafana） |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n monitoring get pod -l app.kubernetes.io/name=prometheus` | 3/3（prometheus + thanos-sidecar + config-reloader） | 重启就断图，看 OOM |
| 2 | target 健康 | `curl -s http://prometheus.monitoring.svc.cluster.local:9090/api/v1/targets \| jq '[.data.activeTargets[] \| select(.health!="up")] \| length'` | **0** | 非 0 见 §4 |
| 3 | 规则数 | `curl -s .../api/v1/rules \| jq '[.data.groups[].rules[]] \| length'` | 75（13 组） | 变少 = 规则文件没加载 |
| 4 | 现在 firing 几条 | `curl -s .../api/v1/alerts \| jq '[.data.alerts[] \| select(.state=="firing")] \| length'` | **0** | 多于 0 逐条看 |
| 5 | TSDB 大小 | `kubectl -n monitoring exec <pod> -- du -sh /prometheus` | 稳定增长，不突增 | 突增看序列基数 |
| 6 | remote-write | `curl -s .../api/v1/status/runtimeinfo` 或看日志 | 无 `remote write` 报错 | Thanos 接收端挂了 |

## 3. 组件与端口

| 项 | 值 |
| --- | --- |
| ClusterIP | `10.98.134.245:9090` |
| 保留期 | `retention.time=3d`（长期数据在 Thanos） |
| 序列数 | 约 14.2 万（141,801） |
| 抓取目标 | **48 / 26 job**（kubelet / cAdvisor / ksm / node-exporter / 各产品 / blackbox / 业务 Pod / thanos 四组件 + minio） |
| 告警规则 | 71 条告警 + 4 条 recording / 13 组（CM `prometheus-rules` 的 `corp-rules.yml`） |

## 4. target 掉了怎么查（最高频）

```bash
# 1) 看哪个 target 挂了
curl -s http://10.98.134.245:9090/api/v1/targets | jq -r '.data.activeTargets[] | select(.health!="up") | "\(.labels.job)\t\(.scrapeUrl)\t\(.lastError)"'

# 2) 判断是"目标没了"还是"抓不到"
kubectl get ep -n <ns> <svc>          # 空 = Pod 没了
kubectl get pod -n <ns>               # 看是否 Running

# 3) 如果目标在但抓不到
kubectl -n monitoring exec <prom-pod> -- \
  wget -qO- --timeout=3 http://<target-ip>:<port>/metrics | head -3
```

> 典型误报：Pod 重建后 IP 变了，而 `Endpoints` 还没刷新（几秒内自愈）；或者某 exporter 挂了但它承载了多个 job，导致一串 `TargetDown` 一起报。

## 5. 加 target / 加规则（改完不用重启）

```bash
# 1) 改清单：抓取配置（CM）和 Deployment 在同一个文件里
vim manifests/monitoring/30-prometheus.yaml

# 2) 应用
kubectl apply -f manifests/monitoring/30-prometheus.yaml

# 3) 什么都不用做，等 30~90 秒
#    同 Pod 的 config-reloader sidecar 每 15s 比对 prometheus.yml + corp-rules.yml 的 md5，
#    一变就 POST /-/reload。kubelet 把 CM 同步进容器要 30~60s，同步完 15s 内触发 reload。

# 4) 确认真的生效（见 5.3，不能靠 grep 注释）
kubectl -n monitoring logs deploy/prometheus -c config-reloader --tail=5
#   期望：2026-12-15T04:20:43Z config changed -> reload:   HTTP/1.1 200 OK
```

### 5.1 为什么以前必须重启，现在不用

ConfigMap 是 **atomic-writer** 方式挂载的：kubelet 更新时不改 `prometheus.yml` 本体，而是新建 `..2026_12_15_04_13_37.xxx/` 目录、把新内容写进去，再把 `..data` 这个软链**原子地**指过去。

- Prometheus 内建 file watcher 监听的是 `prometheus.yml` **这个软链的 mtime**。软链本身没被替换 → **inotify 收不到任何事件**，改完 CM 它完全不知道。这是"改了配置却没生效"的真正原因，不是它不支持热加载。
- 过去只能 `rollout restart`。而 Prometheus 是 `strategy: Recreate`（hostPath 单写者 + TSDB 有 `LOCK` 文件，滚动更新会出现两个 Pod 抢锁 → CrashLoop），所以**每次改一句规则都要中断抓取 30~60s**。

现在补了 `config-reloader` sidecar 专门干这件事，它用的是 prometheus 镜像自带的 busybox（`md5sum`/`wget`/`sh`），不引入新镜像。

### 5.2 什么情况才需要重启

| 改动内容 | 要重启吗 | 说明 |
| --- | --- | --- |
| `prometheus.yml`（加 job、改 interval、加 relabel） | **不用** | 1 分钟内自动生效 |
| `corp-rules.yml`（增删改告警规则） | **不用** | 同上，实测 30~75s |
| Deployment 本体（镜像 / args / resources / volumeMounts / 副本数 / 探针） | **要** | `rollout restart deploy/prometheus`，Pod 会重建，抓取中断 30~60s |
| 配置写错（YAML 语法崩了） | **不用** | reload 失败时 Prometheus **保留旧配置继续跑**，只是 `prometheus_config_last_reload_successful=0`，由 `PrometheusConfigReloadFailed` 告警兜住 |

### 5.3 手动触发 + 验证（两个坑）

```bash
# 不想等 15s 就手动打一次
kubectl -n monitoring exec deploy/prometheus -c prometheus -- \
  wget -q -S -O /dev/null --post-data='' http://127.0.0.1:9090/-/reload
# 期望第一行：HTTP/1.1 200 OK

# 验证：查语义，不是查注释
kubectl -n monitoring exec deploy/prometheus -c prometheus -- \
  wget -qO- http://127.0.0.1:9090/api/v1/status/config | grep -o '你新加的job名'
```

> ⚠️ **坑 1：必须在 Pod 内打 `127.0.0.1:9090`。** 从宿主机 `curl` 集群 ClusterIP 经常不通，`kubectl port-forward svc/prometheus` 实测也是 `Connection refused`，别在宿主上折腾。
>
> ⚠️ **坑 2：`/api/v1/status/config` 查不到注释。** 这个接口返回的是 Prometheus 把 YAML **解析后重新序列化**的内容，注释、缩进、键序全丢。用它验证注释会得到"reload 没生效"的假结论。要验证就加真实语义（临时加个 `- job_name: reload-probe` + `static_configs: []`，看它出不出来，验证完删掉）。
>
> ⚠️ **坑 3：`prometheus_config_last_reload_successful=1` 只说明"最后一次 reload 语法没问题"**，不代表新内容已经加载。真正的判据是 `/api/v1/status/config` 里能不能搜到新加的东西，或 `/api/v1/targets` / `/api/v1/rules` 的计数变化。

### 5.4 新增抓取一律用服务发现，不要写死地址

2026-12-15 做了一次全量改造：改造前有一半 job 是 `static_configs` 写死地址，其中 3 处直接写死节点 IP。后果是节点换 IP、组件换端口、多副本扩容都得靠人记得改配置，忘了就是**静默漏采**——要么没序列，要么 `up=1` 但抓的是别人的数据。

现在除两个"抓自己"的 job，全部走 `kubernetes_sd_configs`：

| 抓什么 | 用哪种 SD | 为什么这么选 |
| --- | --- | --- |
| kubelet、cAdvisor（10250） | `role: node` | 跟着节点走，加节点自动开始抓；`instance` 自动变成节点名（`pxe-boot-test-1`），比 IP 好认 |
| otel-spanmetrics（8890） | `role: pod` + `app=otel-collector` 过滤 | hostNetwork 下 pod IP 就是节点 IP，按 label 过滤保证"只有真跑了 collector 的节点才被抓"，多节点不会冒出一堆 up=0 |
| 其余所有 Service 背后的 Pod | `role: endpoints` | 多副本全抓、Pod 重建换 IP 自动跟随、不用关心 svc 域名 |
| prometheus、thanos-sidecar | 保留 `static_configs: localhost` | 抓的是同一个 Pod 里的自己，SD 没有意义 |

**`role: endpoints` 必须做端口过滤**，否则多端口 Service 会给同一个 Pod 生成多个 target（重复抓取、序列翻倍）：

```yaml
- job_name: thanos-query
  kubernetes_sd_configs:
    - role: endpoints
      namespaces: {names: [monitoring]}
  relabel_configs:
    - source_labels: [__meta_kubernetes_service_name, __meta_kubernetes_endpoint_port_name]
      action: keep
      regex: thanos-query;http      # 这个 svc 还有 grpc:10901，不过滤就会多抓一份
```

三个必须记住的坑：

1. **`role: endpoints` 没有 `__meta_kubernetes_endpoint_port_number`**。它只有 `port_name`；`port_number` 是 `role: pod` 的 `__meta_kubernetes_pod_container_port_number`（process SD 也有，endpoints 没有）。用 number 过滤会取到空值 → **所有 target 被静默 drop**，`/api/v1/targets` 的 `activeTargets` 里一条都没有、`up` 里也看不到任何异常，只能去 `droppedTargets` 里翻。
2. **`kubectl get svc` 的 PORT 列不显示端口名**。ingress-nginx-controller 的 svc 显示 `80/443/10254`（都没有名字），但 endpoints 里的名字是 `http/https/metrics`。要确认 `__meta_kubernetes_endpoint_port_name` 到底取到什么，看 `kubectl get endpoints <svc> -o yaml`。
3. **改标签集会造成一次性的序列重建**。本次给 kubelet/cAdvisor 加了 `node` 标签，同一份指标会新旧两套标签并存：实测 `container_cpu_usage_seconds_total` 无 `node` 标签 359 条 + 有 `node` 标签 359 条，head 序列从 14.2 万短暂涨到 **26.1 万**。这是**暂时的**——旧序列 5 分钟后再无写入，随 head 压实自然消失（约 1~2 小时回落）。看到曲线翻倍别急着改配置。

改完的实测结果：**48 target / 26 job / 0 个非 up**。比改造前多 1 个，多出来的是 `coredns`——它 2 个副本，之前走 svc 只能抓到 1 个后端，另一个的 DNS 延迟和错误一直是盲区。

## 6. 规则编写约定（避免告警噪音）

| 约定 | 原因 |
| --- | --- |
| 必须有 `for:` | 瞬时抖动不该告警，至少 `for: 2m` |
| 用 `expr` 里的 `> 0` 而不是 `== 1` | 浮点精度 |
| 单位写进告警名（`HighCPU` → `CPUUsageHigh`） | 便于抑制与分组 |
| `severity` 只用 `critical` / `warning` / `info` | Alertmanager 路由依赖它 |
| ~~加了 `Watchdog` 类心跳~~ | **2026-12-14 已删除**：常驻 firing 只是噪音，链路故障由 `AlertmanagerDown` 兜底 |

## 7. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 本体日志 | `kubectl -n monitoring logs <prom-pod> --tail=100` |
| 抓取错误 | 上面 §4 的 `lastError` 字段 |
| 自身指标 | `prometheus_tsdb_*`、`prometheus_target_scrapes_*` |
| 看板 | Grafana「Prometheus 自身状态」 |

## 8. 容量与水位

| 项 | 当前 | 阈值 |
| --- | --- | --- |
| 序列数 | 18.7 万 | 30 万以上要考虑降基数 |
| TSDB 大小 | 数百 MB ~ 数 GB（1 周） | 磁盘剩余 < 20% 要缩保留期 |
| 抓取间隔 | 15s（多数 job） | 调大能显著降负载 |
| 单次抓取超时 | 10s | 慢 target 会拖累整个 scrape loop |

## 9. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 全部 |
| 每周 | 看 `TargetDown` 历史；核对规则数 67 |
| 每月 | 备份规则与配置；检查序列基数增长 |
| 每季 | 复核告警规则有效性（删掉永远不触发的、修永远在触发的）；升级 |

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 一堆 `TargetDown` | §4 第 1 条 | 某个 exporter 挂了 / Pod 重建 IP 变了 |
| Grafana 图全空 | `/api/v1/query?query=up` | Prometheus 挂了或 Thanos 数据源不通 |
| 告警不响 | `/api/v1/alerts` 有没有 firing | 规则没加载 / Alertmanager 不通 |
| 磁盘涨得快 | `du -sh /prometheus` | 序列基数爆炸（新 label 带 IP/时间戳） |
| reload 后规则变少 | `promtool check rules` | YAML 语法错，整组被丢弃 |
