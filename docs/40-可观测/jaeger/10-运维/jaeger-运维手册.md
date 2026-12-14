---
title: Jaeger 运维手册
service: jaeger
type: ops
env: [dev, test, prod]
version: v2.23.0
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/tracing/
---

# Jaeger 运维手册

> 全站**唯一的链路后端**（OTel Collector → OTLP → Jaeger v2 → badger 本地存储）。注意它不在 Grafana 里，看 trace 直接开 `https://jaeger.corp.local`。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| Jaeger v2 本体、badger 存储、保留期 | span 的内容与采样策略（应用侧 + OTel） |
| 两个 Service（收数口 / 查询口） | 指标（Prometheus） |
| UI 可用性 | 日志（ELK） |
| 存储卷（Longhorn 5Gi） | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n tracing get pod` | `jaeger-*` 1/1 | 挂 = 链路全丢（OTel 会重试后丢弃） |
| 2 | UI 可达 | `curl -s -o /dev/null -w '%{http_code}' https://jaeger.corp.local/` | 200 | 502 = Pod 没起 |
| 3 | 查询口 | `kubectl -n tracing get svc jaeger-ui -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}'` | `10.109.188.82:16686` | 端口不是 16686 说明 Service 改了 |
| 4 | 能查到 trace | `curl -s 'http://<jaeger-ui>/api/traces/<最近一个trace_id>'` | 有 `"traceID"` | 空 = 存储没写进去 |
| 5 | 存储水位 | `kubectl -n tracing exec <pod> -- df -h /badger` | < 80%（5Gi 卷） | 满了会拒绝写入 |
| 6 | OTel 出口 | `kubectl -n monitoring logs ds/otel-collector --tail=50 \| grep -i 'export'` | 无 `failed` | 导出失败 = Jaeger 收不了 |

## 3. 两个 Service 别搞混（最容易踩的坑）

| Service | 端口 | 用途 |
| --- | --- | --- |
| `jaeger` | **4317** | OTLP gRPC 收数口，给 OTel Collector 用 |
| `jaeger-ui` | **16686** | HTTP 查询口 + UI，给人用 |

**坑**：用 `kubectl get svc jaeger -o jsonpath='{.spec.ports[0].port}'` 拿到的是 4317，拿去 `curl /api/traces/xxx` 会**空返回而不是报错**，看起来像"查不到 trace"。

正确写法：

```bash
J=$(kubectl -n tracing get svc jaeger-ui -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}')
curl -s "http://$J/api/traces/<trace_id>" | head -c 300
```

## 4. 存储（badger，单机文件）

| 项 | 现状 | 说明 |
| --- | --- | --- |
| 类型 | badger（本地 LSM） | 不是分布式，单节点 |
| 位置 | `/badger`（PVC 5Gi，Longhorn） | 单节点下卷是 `degraded`（副本无处分配） |
| 保留 | badger 的 TTL | 未显式配置时按默认，注意卷会满 |
| 写入方式 | 批量（OTel batch 10 秒） | 刚发起的 trace 立刻查**必然查不到** |

调整保留（改 `jaeger-config`，重启生效）：

```yaml
# 例：span 保留 72 小时
storage:
  badger:
    ephemeral: false
    directory: /badger
    ttl:
      spans: 72h
```

## 5. 查 trace 的三种方式

```bash
# 1) 按 trace_id（最准）
curl -s "http://<jaeger-ui>/api/traces/<id>"

# 2) UI 搜索：Service + Operation + Tag 过滤
#    https://jaeger.corp.local → Search → Service: api-gateway

# 3) 从业务日志里拿 trace_id（推荐，最贴近排障）
#    Kibana 搜 "trace_id" → 复制 ID → 回 Jaeger 查
```

> `/api/services` 在 jaeger-ui 上可能返回 `404 page not found`（v2 的 API 路径变化），这不影响 `/api/traces/<id>`。别拿它当健康检查。

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 本体日志 | `kubectl -n tracing logs <pod> --tail=100` |
| 采集情况 | UI → System Architecture / Monitor 页 |
| 自身指标 | Jaeger v2 暴露 `/metrics`（`jaeger_*`） |
| 上游 | OTel Collector 的 `otelcol_exporter_send_failed_spans` |

## 7. 容量与水位

| 项 | 当前 | 阈值 |
| --- | --- | --- |
| badger 卷 | 5Gi | 80% 必须调 TTL 或扩卷 |
| 每日 span 量 | 数百~数千（测试环境） | — |
| 查询延迟 | < 1s | 变慢说明卷快满了 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 4 项 |
| 每周 | 看卷增长；抽查 trace 能否查到 |
| 每月 | 备份配置（`jaeger-config` CM）；评估 TTL 是否合适 |
| 每季 | 演练"清空 badger 后重建"（确认清空是安全操作） |

## 9. 变更与回退

- 改配置：改 `manifests/tracing/` 下 CM → `rollout restart`（重启期间 trace 会丢，OTel 缓冲有限）
- 回退：见 `05-回退/Jaeger-回退.md`
- **彻底重置**：删 PVC 重建（历史 trace 全丢，只在测试环境可接受）

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| UI 打不开 | `kubectl -n tracing get pod` | Pod 挂了 / 网关后端 IP 变 |
| 查 trace 一直 404 | 确认 trace_id 是否正确、是否等了 10 秒 | batch 未落库 / 采样丢弃 |
| 所有 trace 都没了 | `df -h /badger` | 卷满，写入被拒 |
| Jaeger 有数据但 Grafana 没有 | — | **正常**，链路不进 Grafana |
| OTel 报导出失败 | `logs ds/otel-collector \| grep failed` | Jaeger 挂 / 4317 端口不对 |