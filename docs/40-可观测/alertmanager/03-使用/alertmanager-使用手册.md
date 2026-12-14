---
title: Alertmanager 使用手册
service: alertmanager
type: usage
env: [dev, test, prod]
version: 0.27.0
status: active
owner: Morning
updated: 2026-12-13
paths: manifests/monitoring/
---

# Alertmanager 使用手册

> 三个高频场景：**看它到底在报什么**、**让它闭嘴**、**让反复触发的别再刷**。

## 1. 开始之前

```bash
kubectl -n monitoring get pod deploy/alertmanager              # 1/1 或 2/2
curl -sk https://alertmanager.corp.local/api/v2/status | jq -r '.configYAML' | head -20
```

**判据**：`/api/v2/status` 能返回 `configYAML`（内容为当前生效配置）。打不开说明 Pod 挂了或 gateway 拦截。

**最常用的一条命令**（比 UI 快）：

```bash
curl -sk https://alertmanager.corp.local/api/v2/alerts \
  | jq -r '.[] | "\(.labels.alertname)\t\(.labels.severity)\t\(.labels.instance // .labels.pod // "-")\t\(.startsAt)"'
```

**看到什么**：当前所有 firing 的告警，一行一条。

## 2. 第一次上手：「看到有告警但看不到详情」（4 分钟）

### 第 1 步：分清是「告警」还是「分组」

群里收到的那条消息是 **Group**（可能合并了 5 条告警）。UI 的 `/#/alerts` 里是按 **Alert** 展开的。

```bash
# 每条告警的完整内容（含 annotations，即「摘要/说明」那两行）
curl -sk https://alertmanager.corp.local/api/v2/alerts \
  | jq -r '.[] | select(.labels.alertname=="TargetDown") | {alertname:.labels.alertname, instance:.labels.instance, ns:.labels.namespace, summary:.annotations.summary, desc:.annotations.description, since:.startsAt}'
```

**输出示例**：

```json
{
  "alertname": "TargetDown",
  "instance": "10.244.150.40:15020",
  "ns": "argocd",
  "summary": "抓取目标 istio-mesh 掉线：10.244.150.40:15020",
  "desc": "已连续 2 分钟抓不到该 target。...",
  "since": "2026-12-13T06:12:31Z"
}
```

**判据**：能看到 `summary` 和 `desc`。**群消息里只有 summary，`desc`（排查指引）要点链接或看 UI**。

### 第 2 步：UI 里为什么「看不到详细」

常见原因有三个，逐个排：

| 原因 | 现象 | 怎么确认 |
|---|---|---|
| 告警在 Prometheus 是 `pending`，没推过来 | Alertmanager 里查不到 | `curl prometheus/api/v1/alerts` 看 state |
| UI 里分组折叠了 | 只看到一行标题 | 点标题展开，或看 `/#/alerts?filter=` |
| 只看了一条 group 消息 | 群里一条，实际 5 条 | 上面那条 `jq` 命令数一下条数 |

**pending 的判断**：

```bash
curl -sk https://prometheus.corp.local/api/v1/alerts \
  | jq -r '.data.alerts[] | "\(.labels.alertname)\t\(.state)"'
```

**判据**：`state=pending` 就是「规则命中了但没满 `for` 时长」，**不会进 Alertmanager**，所以 UI 里看不到——这是设计如此，不是 bug。

### 第 3 步：确认通知到底发出去没有

```bash
kubectl -n monitoring logs deploy/alertmanager --tail=60 | grep -iE 'notify|error|webhook'
```

**看到什么**：

```
level=info msg="Notify success" receiver=dingtalk-critical
```

**判据**：有 `Notify success`。如果是 `Notify for alerts failed`，后面会跟具体错误（DNS / 401 / timeout）。

### 第 4 步：确认 bridge 通了

```bash
kubectl -n monitoring get pod | grep dingtalk
kubectl -n monitoring logs deploy/dingtalk-bridge --tail=30
```

**判据**：bridge Pod Running 且日志里有 `sent`。bridge 挂了 → Alertmanager 显示 success（它只负责投递到 bridge），但群里没消息。**这是「发了但收不到」最典型的原因。**

## 3. 日常任务

### 任务 A：让某条告警闭嘴（静默）

```bash
# 静默 4 小时
curl -sk -X POST https://alertmanager.corp.local/api/v2/silences \
  -H 'Content-Type: application/json' \
  -d '{
    "matchers": [{"name":"alertname","value":"TargetDown","isRegex":false},
                 {"name":"instance","value":"10.244.150.40:15020","isRegex":false}],
    "startsAt": "'$(date -u +%Y-%m-%dT%H:%M:%SZ)'",
    "endsAt":   "'$(date -u -d '+4 hours' +%Y-%m-%dT%H:%M:%SZ)'",
    "createdBy": "gaochenguang",
    "comment": "argocd 的 istio sidecar 在滚动更新，4h 后自动失效"
  }' | jq -r .silenceID
```

**成功标志**：返回一个 UUID。UI 的 `/#/silences` 里能看到，状态 `Active`。

**静默不是解决**：它只是让通知安静。**到期自动恢复**，所以一定要在 comment 里写清楚为什么，不然 4 小时后会再次炸。

**提前解除**：

```bash
curl -sk -X DELETE https://alertmanager.corp.local/api/v2/silence/<silenceID>
```

### 任务 B：改「反复触发」的提醒频率

「同一条告警每 10 分钟发一次，烦死了」→ 改 `repeat_interval`：

```bash
kubectl -n monitoring get secret alertmanager-config -o jsonpath='{.data.alertmanager\.yaml}' \
  | base64 -d > /tmp/am.yaml
# 编辑 /tmp/am.yaml，把 route 下的 repeat_interval 改成 4h
kubectl -n monitoring create secret generic alertmanager-config \
  --from-file=alertmanager.yaml=/tmp/am.yaml --dry-run=client -o yaml \
  | kubectl -n monitoring apply -f -
kubectl -n monitoring rollout restart deploy/alertmanager
```

**判据**：`/api/v2/status` 的 `configYAML` 里能看到新的 `repeat_interval`。

**注意**：Alertmanager **不能热加载 Secret**，必须重启 Pod。重启会丢失正在计时的分组状态，但告警本身会重新推一次。

### 任务 C：解决「同一条告警反复 firing / resolved」

现象：群里「已恢复」和「触发」来回刷。

三个原因，按顺序查：

```bash
# ① 值在阈值附近抖动 → 看这条指标的历史曲线
curl -sk --get https://prometheus.corp.local/api/v1/query_range \
  --data-urlencode 'query=<告警里的 PromQL>' \
  --data-urlencode "start=$(date -d '-2 hours' +%s)" \
  --data-urlencode "end=$(date +%s)" --data-urlencode 'step=60' | jq '.data.result[0].values[-10:]'
```

| 原因 | 证据 | 修法 |
|---|---|---|
| 指标临界抖动 | 数值在阈值上下反复 | 加 `for: 5m`，或改成 `> 阈值*1.2` |
| `for` 太短 | 告警 2 分钟就 firing | 提到 `5m`~`10m` |
| 目标时有时无（Pod 重启） | `up` 在 0/1 之间跳 | 先修根因（Pod 为什么重启），别调参数 |

**推荐做法**：先加 `for`，再考虑调阈值。加 `for` 是「等它稳定」，调阈值是「降低标准」，性质不同。

### 任务 D：查某个静默为什么没生效

```bash
curl -sk https://alertmanager.corp.local/api/v2/silences \
  | jq -r '.[] | select(.status.state=="active") | "\(.id)\t\(.matchers|map("\(.name)=\(.value)")|join(","))\t\(.endsAt)"'
```

**逐项对**：`matchers` 的 `name`/`value` 必须与告警的**标签名和值完全一致**。`instance` 写 `10.244.150.40` 而告警是 `10.244.150.40:15020` → 不匹配。

**用正则更稳**：

```json
{"name":"instance","value":"10.244.150.40.*","isRegex":true}
```

### 任务 E：彻底删掉一个不需要的告警

**要做三件事，少一件就会「删了还在报」**：

```bash
# ① 删 Prometheus 规则
kubectl -n monitoring get cm prometheus-rules -o yaml > /tmp/r.yaml
# 删掉对应 - alert: 整段
kubectl -n monitoring apply -f /tmp/r.yaml
curl -sk -X POST https://prometheus.corp.local/-/reload

# ② 删产生它的 target（如果服务已下线）
kubectl get servicemonitor,podmonitor -A | grep -i <已下线服务>
kubectl -n <ns> delete servicemonitor <name>

# ③ 清掉 Alertmanager 里残留的 firing
curl -sk https://alertmanager.corp.local/api/v2/alerts | jq -r '.[].labels.alertname' | sort -u
```

**为什么 ② 必须做**：服务已经删了（如 `podinfo`、`webapp`），但 `ServiceMonitor` 还在 → target 永远 DOWN → 规则虽然删了但 `TargetDown` 这条通用规则又会命中。**这是「删了规则还在报」的真正原因。**

**验证**：

```bash
curl -sk --get https://prometheus.corp.local/api/v1/query --data-urlencode 'query=up==0' | jq '.data.result | length'
```

**判据**：返回 `0`（没有 DOWN 的 target）。

### 任务 F：加一条抑制规则（节点挂了别报 20 个 Pod）

```yaml
inhibit_rules:
  - source_matchers: [alertname="NodeDown"]
    target_matchers: [severity=~"warning|critical"]
    equal: [instance]
```

**作用**：当 `NodeDown` 在 firing 时，同 `instance` 的其它告警全部静音。避免「一次故障 30 条通知」。

改法与任务 B 相同，改完要重启。

## 4. 权限与角色

Alertmanager **本身没有用户体系**，靠 gateway Basic Auth：

| 谁 | 怎么访问 |
|---|---|
| 运维 | `https://alertmanager.corp.local` + `monitoring` / `GATEWAY_BASIC_PASS` |
| Prometheus | 内网 `alertmanager:9093`，无认证 |

**风险**：能访问 UI 的人都能创建静默。**静默 = 关掉告警**，这是实质性权限，别把入口开放给所有人。

## 5. 三条红线

1. **不要用长期静默「解决」告警**。设 30 天等于关掉监控，出问题没人知道。静默一律 ≤ 4 小时且写清原因。
2. **不要只删规则不清 target**。`TargetDown` 这类通用规则会继续命中残留的 ServiceMonitor，形成「删了还在报」的死循环。
3. **不要给 `repeat_interval` 设 5 分钟以下**。会让真正需要关注的告警被自己刷走，值班的人会开始忽略群消息。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| UI 里没告警但收到通知 | `api/v2/alerts` 查 | 看的是已 resolve 的历史 |
| UI 里有但群里没收到 | `logs deploy/dingtalk-bridge` | bridge 挂了 / 密钥错 |
| 静默不生效 | `api/v2/silences` 看 matchers | 标签值不精确 |
| 反复触发 | `query_range` 看曲线 | 抖动 / `for` 太短 |
| 告警重复两条 | `jq '.labels.alertname' \| sort \| uniq -d` | 两条规则同义 |
| 改配置不生效 | `api/v2/status` | Secret 改了但没重启 |

钉钉接入与桥接改造细节见 [`../10-运维/alertmanager-运维手册.md`](../10-运维/alertmanager-运维手册.md) §6；企业微信通道已于 2026-12-14 下线。
