---
title: Alertmanager 运维手册
service: alertmanager
type: ops
env: [dev, test, prod]
version: v0.27.0
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/monitoring/30-alertmanager.yaml
---

# Alertmanager 运维手册

> 告警的"路由器"：接收 Prometheus 推来的 firing，按规则去重、分组、抑制、静默，再发给钉钉和邮件。它挂了 → **告警还在产生，但没人收得到**。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| 路由树（route）、receiver、抑制规则 | 告警规则本身（`prometheus/`） |
| 静默（silence）、分组 | 业务是否真的有问题 |
| 钉钉/邮件通道 | 钉钉群与邮件服务器 |
| `Watchdog` 心跳 | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n monitoring get pod -l app=alertmanager` | 1/1 | — |
| 2 | 状态 | `curl -s http://alertmanager.monitoring.svc.cluster.local:9093/api/v2/status \| jq .cluster.status` | `ready` | `disabled` 也正常（单实例） |
| 3 | 当前告警 | `curl -s .../api/v2/alerts \| jq '[.[] \| select(.status.state=="active")] \| length'` | 通常 1（`Watchdog`） | 多了逐条看 |
| 4 | 静默 | `curl -s .../api/v2/silences \| jq '[.[] \| select(.status.state=="active")] \| length'` | 0 或已知的几条 | 有忘记摘的静默会导致真告警被吞 |
| 5 | 通道 | 手工发一条测试告警（§5） | 钉钉群/邮箱收到 | 见 §6 |

## 3. `Watchdog` 是什么，为什么一直 firing

`Watchdog` 是一条**永远 firing 的死信告警**，设计意图是：只要它能一路走到 Alertmanager 并被 receiver 收到，就证明"Prometheus → Alertmanager → 通知通道"这条链是通的。

**所以看到它 firing 不是故障**，反而是好消息。判断告警链路是否健康，看它就行。

## 4. 当前路由结构

```
route:
  receiver: dingtalk-ops        # 默认走钉钉
  group_by: [alertname, namespace]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  routes:
    - matchers: [severity="critical"]
      receiver: dingtalk-ops
    - matchers: [team="platform"]
      receiver: email-ops        # SMTP 仍是占位，实际发不出
```

| receiver | 实际通道 | 状态 |
| --- | --- | --- |
| `dingtalk-ops` | `dingtalk-bridge.monitoring:8080` → 钉钉群 | 可用（实测 `errcode=0`） |
| `email-ops` | SMTP `smtp.example.com` | **占位，发不出** |
| `aiops` | `192.168.200.12:8095` | 定义保留但不引用（服务未运行） |

## 5. 常用操作

```bash
# 手工推一条测试告警（验证通道）
curl -s -X POST http://alertmanager.monitoring.svc.cluster.local:9093/api/v2/alerts \
  -H 'Content-Type: application/json' \
  -d '[{"labels":{"alertname":"TestAlert","severity":"warning","namespace":"monitoring"},
        "annotations":{"summary":"通道测试"},"generatorURL":"http://test"}]'

# 列表
curl -s .../api/v2/alerts | jq -r '.[] | "\(.labels.alertname)\t\(.status.state)\t\(.startsAt)"'

# 建静默（维护窗口用，UTC 时间）
curl -s -X POST .../api/v2/silences -H 'Content-Type: application/json' -d '{
  "matchers":[{"name":"alertname","value":"TargetDown","isRegex":false}],
  "startsAt":"2026-12-14T02:00:00Z",
  "endsAt":"2026-12-14T04:00:00Z",
  "createdBy":"morning","comment":"维护窗口"
}'

# 摘静默
curl -s -X DELETE .../api/v2/silence/<silenceID>
```

## 6. 通道不通怎么查

> **2026-12-14 起没有「通知失败」这条告警了**：原 `AlertmanagerNotifyFailing` 已从 `corp-rules.yml` 删除（自指悖论 + 钉钉 IP 白名单长期抖动，取舍见 `prometheus/07-配置/告警规则体系.md` §8）。所以**通道不通不再会自动报警**，只能靠下面三条自己发现：① `Watchdog` 连续 2 小时没出现；② `alertmanager_notifications_failed_total` 在涨；③ 日志出现 `Notify attempt failed`。

```bash
# 钉钉桥
kubectl -n monitoring get pod -l app=dingtalk-bridge
kubectl -n monitoring logs deploy/dingtalk-bridge --tail=50
curl -s -X POST http://dingtalk-bridge.monitoring:8080/alert -H 'Content-Type: application/json' -d '{"test":true}'

# Alertmanager 侧有没有发出去
kubectl -n monitoring logs <am-pod> --tail=100 | grep -i 'notify\|error'

# 失败计数（不涨=正常；按 integration 分组看是哪个出口）
kubectl -n monitoring exec deploy/prometheus -c prometheus -- wget -qO- \
  'http://127.0.0.1:9090/api/v1/query?query=sum by (integration,reason) (rate(alertmanager_notifications_failed_total[10m]))'
```

**日志里的错误串直接对应修法**，别猜：

| 日志片段 | 含义 | 修法 |
| --- | --- | --- |
| `errcode": 310000` `ip 不在白名单中` | 钉钉群机器人开了 IP 白名单，集群出口 IP 不在里面 | 机器人安全设置改「自定义关键词」（填 `CORP-ALERT`），或加出口 IP 段 |
| `errcode": 130101` `rate limited locally` | bridge 侧限速，通常是前面失败重试堆积 | 先修上一条，限速会自愈 |
| `Connection unexpectedly closed`（`mail` 字段） | 邮件出口 `smtp.example.com` 是占位，无真实 MTA | 填真实 SMTP，或删掉 `email-ops` receiver |
| `status code 500` 但无 errcode | bridge 自身异常 | `logs deploy/dingtalk-bridge` 看 Python 栈 |

## 7. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 本体日志 | `kubectl -n monitoring logs <am-pod> --tail=100` |
| 通知失败 | 同上，grep `notify` |
| 自身指标 | `alertmanager_notifications_total`、`alertmanager_notifications_failed_total` |
| UI | `https://alertmanager.corp.local`（Basic Auth） |

## 8. 容量与水位

| 项 | 当前 | 说明 |
| --- | --- | --- |
| 副本 | 1 | 单实例，挂了告警不丢（Prometheus 会重试），但没有兜底 |
| 告警量 | 通常 1 条（Watchdog） | 突发时会涨 |
| 静默 | 应保持 0 | 残留静默会吞告警 |

## 9. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 4 项 |
| 每周 | 核对静默列表；看通知失败计数 |
| 每月 | 备份 `alertmanager.yml`；复核路由树 |
| 每季 | 修 SMTP 占位；复核 receiver 与团队对应关系 |

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 该告警没收到 | `/api/v2/alerts` 有没有这条 | 规则没触发 / 被静默 / 通道挂 |
| 收到重复告警 | 看 `repeat_interval` | 默认 4h，需要调 |
| 钉钉群没消息 | `logs deploy/dingtalk-bridge` | token 失效 / 桥挂了 |
| 告警刷屏 | `/api/v2/alerts` 按 alertname 聚合 | 缺抑制规则或 `for:` 太短 |
| `Watchdog` 消失 | `/api/v2/alerts` | **这是真问题**，链路断了 |