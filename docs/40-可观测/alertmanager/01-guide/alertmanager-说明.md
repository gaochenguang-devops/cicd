---
title: Alertmanager 是什么
service: alertmanager
type: guide
env: [dev, test, prod]
version: 0.27.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/monitoring/
---

# Alertmanager 是什么

## 1. 一句话

**告警的分发与去重中心**：Prometheus 算出「有问题」后把告警交给它，它负责**分组、抑制、静默、发给钉钉/企业微信**。

没有它，Prometheus 要么不发通知，要么同一条问题刷屏几百遍。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 分组（同一服务的 5 条告警合成 1 条） | 不判定告警（规则在 Prometheus） |
| 抑制（节点挂了就别再报它上面的 20 个 Pod） | 不存指标 |
| 静默（维护窗口内不说话） | 不做 AI 分析（那是 bridge 之外的事） |
| 多渠道发送（钉钉 / 企业微信） | 不做值班排班 |

**关键分工**：**「该不该报警」在 Prometheus，「报给谁、报几次」在 Alertmanager**。所以「告警反复触发」要分两头看：规则的条件（Prometheus）和分组的 `repeat_interval`（Alertmanager）。

## 3. 在你这套环境里长什么样

```
Prometheus（规则命中，for: 2m）
   │ POST /api/v2/alerts
   ▼
Alertmanager 0.27.0（ns monitoring）
   ├── route: severity=critical → dingtalk-critical
   ├── route: severity=warning  → wechat-warning
   ├── inhibit_rules: TargetDown 抑制同实例的其它告警
   └── 静默（UI 手工创建，带过期时间）
   │
   ▼ webhook
dingtalk-bridge / wechat-bridge（把 JSON 转成渠道格式）
   ▼
群消息
```

| 项 | 值 |
|---|---|
| 版本 | `prom/alertmanager:v0.27.0` |
| 命名空间 | `monitoring` |
| 入口 | `https://alertmanager.corp.local` |
| 配置 | Secret `alertmanager-config`（含 webhook 地址和密钥） |
| 分组等待 | `group_wait: 30s` |
| 重复间隔 | `repeat_interval: 4h`（critical 可能更短） |
| 关键凭据 | `.env` 的 `DINGTALK_SECRET`、`AIOPS_TOKEN` |

## 4. 必须知道的 5 个概念

**Route（路由）**：一棵匹配树。按 `severity`、`namespace` 等标签决定「这条告警走哪条路」。

**Group（分组）**：`group_by: [alertname, namespace]` 表示「同名同命名空间的告警合成一条消息」。这是防刷屏的核心。

**Inhibit（抑制）**：规则形式「当 A 在 firing 时，压制 B」。典型：`TargetDown` 压制同实例的 `HighErrorRate`。

**Silence（静默）**：手工创建的「一段时间内别报」。**带过期时间，到期自动失效**，不需要记得关。

**`repeat_interval`**：一条告警持续 firing 时，隔多久再发一次。设 4h = 每 4 小时提醒一次。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Prometheus | 唯一告警来源 |
| dingtalk-bridge / wechat-bridge | 格式转换 + 发送 |
| Grafana | 图上看标注（Annotation） |
| gateway | 入口（Basic Auth） |
| ELK | `es-alerts` 把日志告警也送进来 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| UI（看当前告警） | `https://alertmanager.corp.local` |
| 告警列表 | `/#/alerts` |
| 静默管理 | `/#/silences`（**最常用**） |
| 状态（配置是否加载） | `/#/status` |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 收到告警但 UI 里看不到详情 | 看的是 `/#/alerts` 的折叠态；点开或看 `annotations` |
| 同一个告警反复发 | `repeat_interval` 太短 / 规则条件在临界值抖动 |
| 告警发了但群里没消息 | bridge Pod 挂了 / webhook 密钥错 |
| 静默了还在发 | 静默的 matcher 没匹配上（标签写错） |
| 告警重复两条 | 两条规则命中同一问题，或两个 Prometheus 实例都发 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么看详情、怎么静默、怎么解决反复触发 | [`03-usage/alertmanager-使用手册.md`](../03-usage/alertmanager-使用手册.md) |
| 怎么接企业微信 / 钉钉 | [`07-config/企业微信告警接入教程.md`](../07-config/企业微信告警接入教程.md) |
| AI 告警研判怎么用 | [`07-config/AI告警研判.md`](../07-config/AI告警研判.md) |
| 告警怎么接入 | [`02-install/告警接入.md`](../02-install/告警接入.md) |
| 规则怎么写 | [`../prometheus/07-config/告警规则体系.md`](../../prometheus/07-config/告警规则体系.md) |
