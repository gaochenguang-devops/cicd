---
title: alertmanager 对接
service: alertmanager
type: interop
env: [all]
version: 0.27.0
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/monitoring/
---

# alertmanager 对接

## 1 我在链路里的位置

**L5 的告警出口。** Prometheus 推给我，我按路由分给钉钉/微信/邮件。

```
Prometheus（prometheus-rules 触发）
   │  POST /api/v2/alerts
   ▼
Alertmanager（9093）──route──┬──► dingtalk-bridge ──► 钉钉群（加签）
                             ├──► wechat-bridge   ──► 企业微信群
                             └──► 邮件（secret alert-mailbox）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 上游 | Prometheus | HTTP 9093 | 唯一的告警来源 |
| 下游 | dingtalk-bridge | HTTP | `DINGTALK_SECRET` 加签 |
| 下游 | wechat-bridge | HTTP | 企业微信 webhook |
| 下游 | 邮件 | SMTP | `alert-mailbox` secret |
| 入口 | gateway | `https://alertmanager.corp.local`（Basic `monitoring`） | → `10.103.87.112:9093` |
| 被监控 | Prometheus | 9093 `/metrics` | job `alertmanager` |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 配置载体 | ConfigMap `alertmanager-config` | **改完必须重启 Pod**（不支持 reload） |
| 静默 | UI / API，≤4h，必须写 comment | 长期静默应改规则 |
| 抑制 | `TargetDown` 抑制同实例其他告警 | 防刷屏 |
| 存储 | 无 PVC（silence 存本地，重启丢） | 可接受，但要知情 |

## 4 关键配置

```yaml
route:
  receiver: dingtalk
  group_by: [alertname, instance]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h            # 反复触发的告警多久再发一次
  routes:
    - matchers: [severity="critical"]
      receiver: dingtalk
    - matchers: [alertname="TargetDown"]
      receiver: dingtalk
```

```bash
# 改配置后的正确顺序（不能只 apply）
kubectl -n monitoring apply -f alertmanager-config.yaml
kubectl -n monitoring rollout restart deploy/alertmanager
# 看到什么算成功：Pod 重启后 UI 的 Status 页显示新配置 hash
```

## 5 自检

```bash
# ① 活着
curl -s -o /dev/null -w '%{http_code}\n' -u monitoring:$GATEWAY_BASIC_PASS https://alertmanager.corp.local/-/ready
# 看到什么算成功：200

# ② 当前 firing 列表
curl -s http://alertmanager.monitoring:9093/api/v2/alerts | grep -o '"alertname":"[^"]*"' | sort | uniq -c
# 看到什么算成功：计数表；若某告警重复很多次说明 group 配置有问题

# ③ 配置是否已加载
curl -s http://alertmanager.monitoring:9093/api/v2/status | grep -o '"cluster":{"status":"[^"]*"'
# 看到什么算成功：status 为 ready/disabled

# ④ 发一条测试告警到钉钉
curl -s -X POST http://alertmanager.monitoring:9093/api/v2/alerts \
  -H 'Content-Type: application/json' -d '[{
    "labels":{"alertname":"TestAlert","severity":"info","instance":"manual"},
    "annotations":{"summary":"链路测试"}}]'
# 看到什么算成功：钉钉群 30 秒内收到「TestAlert」

# ⑤ bridge 是否在跑
kubectl -n monitoring get pod | grep -E 'dingtalk|wechat'
# 看到什么算成功：Running
```

## 6 反复触发怎么收敛

| 现象 | 根因 | 处置 |
|---|---|---|
| 同一告警每 4h 报一次 | `repeat_interval` 太短 | 调到 12h 或修根因 |
| 删了规则还报 | target 仍 DOWN，通用规则命中 | 删 target / job，不只删规则 |
| 告警风暴 | 缺抑制规则 | 加 `TargetDown` 抑制 |
| 钉钉没收到但 UI 有 | bridge 挂 / 加签错 | 看 bridge 日志 `sign not match` |

## 7 相关

- [alertmanager 说明](../01-guide/alertmanager-说明.md)
- [告警接入](../02-install/告警接入.md)
- [企业微信告警接入教程](../07-config/企业微信告警接入教程.md)
- [AI 告警研判](../07-config/AI告警研判.md)
- [监控与告警对接](../../../70-关联与对接/interop/07-config/监控与告警对接.md)
- [prometheus 对接](../../prometheus/09-interop/prometheus-对接.md)
