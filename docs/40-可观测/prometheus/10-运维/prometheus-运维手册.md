---
title: Prometheus 运维手册
service: prometheus
type: ops
env: [dev, test, prod]
version: v2.55.1
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/monitoring/
---

# Prometheus 运维手册

> 指标的唯一采集与告警引擎：**47 个抓取目标全 up、74 条 rules（70 告警 + 4 recording）/ 13 组**。它挂了不会让业务中断，但你会立刻失去所有告警能力，而且 Grafana 的指标图全部断在挂掉的那一刻。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| 抓取配置（scrape_configs）、规则（rules） | 各 exporter 自身是否正常（那是被监控方） |
| TSDB 存储与保留期（1 周） | 长期存储（Thanos） |
| 告警规则与 for 时长 | 告警怎么发出去（Alertmanager） |
| 与 Thanos 的 remote-write | 看板（Grafana） |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n monitoring get pod -l app=prometheus` | 1/1 | 重启就断图，看 OOM |
| 2 | target 健康 | `curl -s http://prometheus.monitoring.svc.cluster.local:9090/api/v1/targets \| jq '[.data.activeTargets[] \| select(.health!="up")] \| length'` | **0** | 非 0 见 §4 |
| 3 | 规则数 | `curl -s .../api/v1/rules \| jq '[.data.groups[].rules[]] \| length'` | 74（13 组） | 变少 = 规则文件没加载 |
| 4 | 现在 firing 几条 | `curl -s .../api/v1/alerts \| jq '[.data.alerts[] \| select(.state=="firing")] \| length'` | **0** | 多于 0 逐条看 |
| 5 | TSDB 大小 | `kubectl -n monitoring exec <pod> -- du -sh /prometheus` | 稳定增长，不突增 | 突增看序列基数 |
| 6 | remote-write | `curl -s .../api/v1/status/runtimeinfo` 或看日志 | 无 `remote write` 报错 | Thanos 接收端挂了 |

## 3. 组件与端口

| 项 | 值 |
| --- | --- |
| ClusterIP | `10.98.134.245:9090` |
| 保留期 | `retention.time=1w` |
| 序列数 | 约 18.7 万 |
| 抓取目标 | 41（kubelet / cAdvisor / ksm / node-exporter / 各产品 / blackbox / 业务 Pod） |
| 告警规则 | 70 条告警 + 4 条 recording / 13 组（CM `prometheus-rules` 的 `corp-rules.yml`） |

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

## 5. 加 target / 加规则

```bash
# 1) 改清单（抓取）
vim manifests/monitoring/20-prometheus-config.yaml

# 2) 应用
kubectl apply -f manifests/monitoring/20-prometheus-config.yaml

# 3) 热加载（不用重启，前提是开了 --web.enable-lifecycle）
curl -X POST http://10.98.134.245:9090/-/reload

# 4) 确认规则数没少
curl -s http://10.98.134.245:9090/api/v1/rules | jq '[.data.groups[].rules[]] | length'
```

**关键**：reload 失败时 Prometheus 会保留旧配置，不会挂掉。所以每次 reload 后必须核对 §2 的第 2、3 项数字。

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
