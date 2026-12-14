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
| 钉钉/邮件通道 | — |
| ~~`Watchdog` 心跳~~（2026-12-14 已删除，见 §3） | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n monitoring get pod -l app=alertmanager` | 1/1 | — |
| 2 | 状态 | `curl -s http://alertmanager.monitoring.svc.cluster.local:9093/api/v2/status \| jq .cluster.status` | `ready` | `disabled` 也正常（单实例） |
| 3 | 当前告警 | `curl -s .../api/v2/alerts \| jq '[.[] \| select(.status.state=="active")] \| length'` | **0**（正常时） | 多了逐条看 |
| 4 | 静默 | `curl -s .../api/v2/silences \| jq '[.[] \| select(.status.state=="active")] \| length'` | 0 或已知的几条 | 有忘记摘的静默会导致真告警被吞 |
| 5 | 通道 | 手工发一条测试告警（§5） | 钉钉群/邮箱收到 | 见 §6 |

## 3. `Watchdog` 已删除（2026-12-14）

`Watchdog` 曾是规则组 `corp-heartbeat` 里的一条**永远 firing 的死信告警**（`expr: vector(1)`），设计意图是：只要它能一路走到 Alertmanager 并被 receiver 收到，就证明"Prometheus → Alertmanager → 通知通道"这条链是通的。

**实际运行下来弊大于利**：它 100% 时间处于 firing，Grafana 告警面板、AM 告警列表、每次巡检的"当前告警数"永远是 1，交接时总要解释一遍"这不是故障"。真正的链路故障已有 `AlertmanagerDown`（`up{job="alertmanager"} == 0`）兜底。

**删掉的三处**：

1. `31-corp-rules.yaml` 的 `corp-heartbeat` 组（规则数 67 → **66**，组数 13 → **12**）
2. `40-alertmanager.yaml` 里 `matchers: ['alertname="Watchdog"']` 的专用子路由
3. 各文档里的期望值（"当前告警数"应为 **0**）

**想验证链路时不要加回规则**，用一次性测试告警代替：

```bash
kubectl -n monitoring exec deploy/alertmanager -- amtool alert add TestHeartbeat \
  alertname=TestHeartbeat severity=info --alertmanager.url=http://localhost:9093
```

钉钉群收到即说明链路通；它会随 `resolve_timeout: 5m` 自动过期，不留残留。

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

> **2026-12-14 起没有「通知失败」这条告警了**：原 `AlertmanagerNotifyFailing` 已从 `corp-rules.yml` 删除（自指悖论 + 钉钉 IP 白名单长期抖动，取舍见 `prometheus/07-配置/告警规则体系.md` §8）。同日 `Watchdog` 心跳也一并删除（见 §3）。所以**通道不通不再会自动报警**，只能靠下面两条自己发现：① `alertmanager_notifications_failed_total` 在涨；② 日志出现 `Notify attempt failed`。想主动确认时用 §3 末尾的一次性 `amtool alert add` 测试。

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
| `Connection unexpectedly closed`（`mail` 字段） | `SMTP_HOST=smtp.qq.com`，465 端口 TLS 握手能到 `250`，但 **`login` 阶段被对端直接断开** —— 授权码失效或被 QQ 侧风控（当日高频发信） | 重新生成 QQ 邮箱授权码写入 secret `alert-mailbox`，或换企业邮箱；详见 §6.1 |
| `status code 500` 但无 errcode | bridge 自身异常 | `logs deploy/dingtalk-bridge` 看 Python 栈 |

### 6.1 2026-12-14 邮箱被刷屏：成因与已落地处置

现象：邮箱一分钟收到多封同样的 `JenkinsBuildFailed` / `JenkinsBuildSlow`，全标「刚刚」。

三个因素叠加：

1. **两条告警都是真的且会常驻**。`#89` 构建 `FAILURE`、耗时 241 分钟（卡在生产审批 `input` 上 4 小时后被驳回）。两条规则都只看「最后一次构建」，所以只要 #89 是最后一次，就一直 firing 到下一次成功构建。
2. **重试放大**。钉钉 500 → AM 按退避重试（最多 16 次），旧版 bridge `push()` 之后**无条件** `send_mail()`，每次重试都发一封。
3. **分组独立**。AM 按 alertname 分组，两条告警各自重试，邮件量翻倍。

已落地的三处改动（`manifests/monitoring/43-dingtalk-bridge.yaml`）：

| 改动 | 作用 | 验证方式 |
| --- | --- | --- |
| `send_mail_dedup()`：按 `sha1(主题+正文)` 做 600s 窗口去重，**先记 seen 再发** | 同一条告警 10 分钟内只尝试投递一次；失败也记，避免每次重试都重拨 SMTP | 连发两次同 payload，第二次响应含 `"deduped": true` |
| SMTP 失败后熔断 600s（`MAIL_BACKOFF_SEC`），期间只跳过不重拨 | 断开「刷屏 → 被 QQ 临时封 → 解封 → 再刷屏」的循环 | 失败后日志出现 `→ 熔断 600s`，随后响应 `reason` 为 `mail backoff …` |
| 钉钉**配置类永久错误**（`310000/300001/400013/400101/400102`）返回 200 | IP 白名单这类错误重试一万次也不会成功，返回 200 让 AM 停止重试，不再刷日志和 SMTP | 日志出现 `permanent failure errcode=310000，已停止 AM 重试` |
| `JenkinsBuildSlow` 表达式加 `unless on (jenkins_job) (…last_build_result == 0)` | 失败构建不再同时报「慢」，同一件事只发一条 | 规则 reload 后 firing 从 3 条降到 2 条（`JenkinsBuildFailed` + `Watchdog`）；`Watchdog` 同日删除后只剩 1 条 |

**邮件失败的真实性质（实测，2026-12-14）**：不是配置错、也不是授权码永久失效，而是**QQ 邮箱对高频发信的临时风控**。同一份代码在打补丁前后各测一次：高频重试期间 `login` 阶段被直接断开（`SMTPServerDisconnected`），停止重试约 20 分钟后 `smtplib` 又能正常 `sent`。所以「邮件发不出去」是**结果**，起因还是重试放大——把重试止住，通道自己就恢复了。

> 代价提示：修完后 `JenkinsBuildFailed` 仍会按 `repeat_interval: 4h` 每 4 小时发一封，直到 `maven-demo-pipeline` 下一次构建成功。要彻底安静只有两条路：把 #89 的失败原因处理掉重跑一次，或对这条告警做静默（`amtool silence add alertname=JenkinsBuildFailed`）。

还剩一件**只能人工做**的事：把钉钉群机器人的安全设置从「IP 地址段」改成「加签」或「自定义关键词」——bridge 已支持加签（`DINGTALK_SECRET` 存在时自动 `sign_url()`），改完立刻恢复，不需要动集群。

```bash
# 确认去重已生效（应看到 dedup 或 permanent failure 日志）
kubectl -n monitoring logs deploy/dingtalk-bridge --tail=30 | grep -E 'dedup|permanent'
# 确认邮件失败点（不发送，只登录）
kubectl -n monitoring exec -i deploy/dingtalk-bridge -- python3 -c "
import smtplib,ssl,os
s=smtplib.SMTP_SSL(os.environ['SMTP_HOST'],int(os.environ['SMTP_PORT']),timeout=10,context=ssl.create_default_context())
s.ehlo(); print(s.login(os.environ['SMTP_USER'],os.environ['SMTP_PASS']))"
```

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
| 告警量 | 通常 **0 条**（心跳已删） | 突发时会涨 |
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
| 收到 `TestHeartbeat` 测试告警 | 钉钉群 | 正常应收到；收不到说明钉钉→bridge 断了 |