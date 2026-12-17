---
title: AI 告警研判与日志研判
service: alertmanager
type: config
env: [dev, test, prod]
version: 0.27.0
status: active
owner: Morning
updated: 2026-12-12
---

# AI 告警研判与日志研判

用本机 Ollama 上的大模型给 Alertmanager 告警和现场日志做**结构化研判**：告警进来先看是不是噪声、紧急度多高、下一步查什么；日志贴进来直接给根因假设与可执行命令。不引入新的重型组件——**一个纯标准库 Python 进程 + systemd**，前端只暴露 HTTP 接口。

> 全部内容为 2026-11-29 在本环境实测：`deepseek-r1:8b` 与 `qwen2.5:7b-instruct` 均跑通；`/alert` 全链路（Alertmanager → 网关 → Ollama → JSONL）注入真实告警验证通过。

---

## 1. 为什么这么做（取舍）

| 选项 | 结论 | 原因 |
| --- | --- | --- |
| 装一套 LangChain / FastAPI 服务 | 不选 | 单节点已跑 104 个 Pod，再引依赖只会增加故障面；研判只需要「HTTP 收 → 调模型 → 解析 JSON」 |
| 网关跑在 K8s 里 | 暂不选 | 模型在 Windows 宿主 `192.168.200.1:11434`，网关放宿主直连最短路径；K8s 内访问要过 NAT 且要维护镜像 |
| Alertmanager 同步调模型 | 不选 | 模型单次 2–30 s，同步会把 Alertmanager 的 webhook 卡死、拖垮通知队列 |
| 直接上 R1 做默认模型 | 不选 | R1 的 thinking 会吃掉整个 token 预算，content 常常为空；改用 `qwen2.5:7b-instruct` 后单次 2–6 s、输出稳定中文 JSON |

一句话：**告警侧异步排队 + 去重限速，日志侧同步直答；模型选「不思考」的 instruct 版**。

---

## 2. 现状（**未接入生产路由**）

> **2026-12-17 更新：本文已被《[告警研判服务](告警研判服务.md)》取代。** 新方案跑在 Windows 宿主 `apps/alert-triage`（:8095），
> 规则 skill 必出结论、模型可选、Prometheus 补上下文，并已通过 Alertmanager 的 `triage-local` 旁路路由接入。
> 下文的 systemd 网关（`aiops-gateway`）与 `AIOPS_TOKEN` 流程**仅作历史设计参考**，排障与新配置一律看新文档。
>
> **当时的运行态（2026-12-12 核实）**：`systemctl is-active aiops-gateway` 为 `inactive`，`:8095` 无监听。该链路曾经是 Alertmanager 的主 receiver，结果导致**所有告警 100% 投递失败**（`AlertmanagerNotifyFailing` 长期 critical），2026-12-12 已把路由切到 `dingtalk-ops`，`aiops` 仅保留 receiver 定义。本文按「设计 + 2026-11-29 实测」阅读，要重新启用见 §9，切回路由前务必把 URL 里的 `${AIOPS_TOKEN}` 换成明文真值（Alertmanager 不展开环境变量），否则网关 401。


```
Alertmanager (ns monitoring)
   │  route.receiver=aiops（主线，全部告警先给 AI 网关）
   ▼
aiops-gateway  (宿主 systemd, :8095, 纯标准库 python3)
   │  /alert   202 异步入队（去重/限速/队列）
   │  /diagnose 同步研判
   ▼
Ollama (Windows 宿主 192.168.200.1:11434)
   └─ qwen2.5:7b-instruct（默认）/ deepseek-r1:8b（可指定）
        │
        ▼
   verdict JSON：summary / impact / likely_causes / next_checks / urgency / noise
        │
        ├─ 内存环形最近 50 条 → GET /alerts
        └─ /data/aiops/aiops.jsonl（20MB 轮转 .1）
```

| 项 | 实测值 |
| --- | --- |
| 模型速度 | `qwen2.5:7b-instruct`：2.2–6 s/次，输出 47–163 token；`deepseek-r1:8b`：22–45 s，且易空返回 |
| 显存 | R1 8B 全量进显存（`size_vram` 5.5GB），约 24 tok/s；qwen2.5:7b 同理走 GPU |
| 网络 | 服务器 → `192.168.200.1:11434` 直通，`/api/tags` 3–12 ms |
| 告警链路 | 注入 critical 告警 10 s 内到达网关，202 入队，1 次研判写盘 |
| 去重 | 同 `groupKey` 1 小时内重复投递返回 `deduped:true`，不消耗 GPU |

---

## 2.1 降噪：blackbox-exporter 挂掉会怎样（四层拦截）

探测器一挂，`probe_success` 全变 0，本来会炸出「13 条 TargetDown + 13 条 EntryProbeFailed + 证书告警」。现在按四层顺序拦：

| 层 | 在哪 | 做什么 | 效果 |
| --- | --- | --- | --- |
| ① 根因识别 | Prometheus 规则 | 三条根因：`BlackboxExporterDown`、`NodeExporterDown`、`KubeStateMetricsDown`，统一 `for: 30s`，表达式都写成「值异常 **or** 序列消失」 | 把「采集器/探测器死了」和「业务真挂了」区分开；Pod 被删也能判出来 |
| ② 抑制 | Alertmanager `inhibit_rules` | `BlackboxExporterDown` → `TargetDown/EntryProbeFailed/TLSCert*`，**不设 equal，全量压** | 13+13 条派生告警直接不进通知队列 |
| ③ 分组/去重 | Alertmanager route + 网关 | `group_by=[alertname,namespace,instance]`、`group_wait 10s`；网关再按 `groupKey` 1h 去重 | 同批只算一次 |
| ④ 根因窗口 | aiops-gateway | 根因告警研判为真后开 600 s 窗口，窗口内派生告警**不调用模型**，直接写 `noise=true` 记录 | 省 GPU，群里不刷屏 |

④ 的判定集合可配（`AIOPS_ROOT_ALERTS` / `AIOPS_DERIVED_ALERTS` / `AIOPS_ROOT_WINDOW_SEC`），默认根因含 `TargetDown / BlackboxExporterDown / NodeExporterDown / KubeStateMetricsDown / KeycloakDown / GrafanaDown / PrometheusDown`，派生含 `EntryProbeFailed / TLSCert* / PodNotReady / PodCrashLooping / NodeDisk* / NodeMemory* / NodeLoadHigh / DeploymentReplicasMismatch`。

实测两段（2026-11-29）：

```
# ② 抑制层：注入 3 条，只有根因 active
BlackboxExporterDown  inhibitedBy=[]
EntryProbeFailed      inhibitedBy=['be7b016223890424']   ← 被根因压住
TargetDown            inhibitedBy=['be7b016223890424']

# ④ 网关层：先推 TargetDown，再推 EntryProbeFailed
13:46:09 triaged noise=False urgency=P2 ms=3503
13:46:09 root window opened: TargetDown for 600s
13:46:21 suppressed ... by root=TargetDown          ← 未调模型
stats: triaged=1 suppressed=1 llm_ms_total=3503
```

结果：探测器挂掉时群里只有 1 条「探测器不可用」+ 1 条 AI 研判，不再是 26 条红点。

---

## 3. 部署（4 步）

```powershell
# 1) 上传代码
python scripts\tools\ssh_exec.py --put "scripts\aiops\gateway.py=>/data/aiops/gateway.py"

# 2) 生成 env + systemd 并启动（占位符由 ssh_exec 按 .env 渲染）
python scripts\tools\ssh_exec.py --script scripts\aiops\install.sh --timeout 120

# 3) 上传运维 CLI
python scripts\tools\ssh_exec.py --put "scripts\aiops\diag.sh=>/root/aiops-diag.sh"

# 4) 自检
python scripts\tools\ssh_exec.py "curl -sS http://127.0.0.1:8095/healthz"
```

`healthz` 返回 `ollama.ok=true` 且 `models` 里能看到目标模型即就绪。端口 **8095**（8082 被宿主 ruby 占用，别再试）。

配置文件 `/data/aiops/aiops.env`（600，不入库）：

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `OLLAMA_URL` | `http://192.168.200.1:11434` | Windows 宿主 VMnet8 地址 |
| `AIOPS_MODEL` | `qwen2.5:7b-instruct` | 默认模型；R1 建议只在深度分析时点名用 |
| `AIOPS_TOKEN` | 48 位 hex | 所有接口 `?token=`，空则无鉴权（仅限可信内网） |
| `AIOPS_PORT` | `8095` | 监听端口 |
| `AIOPS_NUM_PREDICT` | `900` | token 预算；R1 至少 900，否则 thinking 吃光 |
| `AIOPS_JSON_MODE` | `1` | 请求带 `format:"json"`，强制结构化输出 |
| `AIOPS_LLM_TIMEOUT` | `180` | 单次模型调用超时 |
| `AIOPS_RATE_LIMIT_SEC` | `15` | 两次研判最小间隔 |
| `AIOPS_DEDUP_TTL_SEC` | `3600` | 同告警组去重窗口 |
| `AIOPS_MAX_QUEUE` | `12` | 队列上限，满了丢并计 `dropped` |
| `AIOPS_MAX_TEXT` | `6000` | 送模型前日志截断长度 |
| `AIOPS_NOTIFY_URL` | 空 | 研判结论回推的 bridge webhook（`http://<bridge ClusterIP>:8080/webhook`）；空则只写库 |
| `AIOPS_ROOT_ALERTS` | `TargetDown,BlackboxExporterDown,…` | 认定为根因的告警名，研判为真时开窗口 |
| `AIOPS_DERIVED_ALERTS` | `EntryProbeFailed,TLSCert*,…` | 窗口期内直接判噪声、不调模型的派生告警 |
| `AIOPS_ROOT_WINDOW_SEC` | `600` | 根因窗口时长 |

---

## 4. 接口

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| POST | `/alert?token=` | Alertmanager webhook；立即 202，后台异步研判 |
| POST | `/diagnose?token=` | 同步研判：`{"text": "...", "question": "...", "model": "..."}`（`model` 可选） |
| GET | `/alerts?token=&limit=` | 最近研判结果（环形 50 条） |
| GET | `/healthz` | 自身 + Ollama 连通性 |
| GET | `/metrics` | Prometheus 文本格式：received/deduped/dropped/triaged/failed/队列深度 |

鉴权一律 query 传 `AIOPS_TOKEN`；模型不可达或解析失败返回 503/`parse_error`，不会伪造结论。

### 4.1 接 Alertmanager（当前：AI 主线，钉钉在后）

```yaml
route:
  receiver: aiops                       # 全部告警先进 AI 网关
  group_by: ['alertname', 'namespace', 'instance']
  group_wait: 30s
  routes:
    - matchers: ['severity="critical"']
      receiver: aiops
      group_wait: 10s
      repeat_interval: 30m
receivers:
  - name: aiops
    webhook_configs:
      - url: 'http://192.168.200.12:8095/alert?token=${AIOPS_TOKEN}'
        send_resolved: false
        max_alerts: 8
  - name: dingtalk-ops                  # 未路由，保留作网关故障时一键回切
    webhook_configs:
      - url: 'http://dingtalk-bridge.monitoring.svc.cluster.local:8080/webhook'
```

推送由网关做：`notify_verdict()` 把结论包成 Alertmanager 载荷 → `dingtalk-bridge` → 钉钉群，消息头是 `AI 研判（模型 xxx，N ms，判定：真实告警）`。模型故障时 `forward_raw()` 把原始载荷原样转发，告警不丢。

改完必须**重新渲染 + apply + reload**，且注意 ConfigMap 挂载到 Pod 内文件有 30–60 s 同步延迟：

```bash
python scripts\secrets\render.py manifests\monitoring\40-alertmanager.yaml --out rendered\am.yaml
# 上传后
kubectl apply -f /tmp/am-rendered.yaml
kubectl -n monitoring exec deploy/alertmanager -- wget -qO- --post-data='' http://localhost:9093/-/reload
# 校验：运行中的配置里要有 aiops
kubectl -n monitoring exec deploy/alertmanager -- wget -qO- http://localhost:9093/api/v2/status | grep -c aiops
```

`grep -c` 为 0 就说明 reload 读的是旧文件，等 1 分钟再 reload 一次（本次就踩了这个坑）。

---

## 5. 日常用法

### 5.1 服务器端 CLI（`/root/aiops-diag.sh`）

```bash
# 看某个 Pod 最近 120 行日志并研判
/root/aiops-diag.sh --kubectl webapp pod webapp-backend-7c9f8d6b5f-x2k8p 120 "为什么反复重启？"

# 看某个 systemd 单元
/root/aiops-diag.sh --journal kubelet "kubelet 为什么报 eviction？"

# 看文件 / 管道
/root/aiops-diag.sh --file /var/log/messages 200
journalctl -u gitlab-runner --since "10 min ago" | /root/aiops-diag.sh --stdin

# 回看最近研判
/root/aiops-diag.sh --alerts 5
```

token 由脚本从 `aiops.env` 读取，命令行里不出现明文。

### 5.2 手工接口调用

```bash
TOKEN=$(sed -n 's/^AIOPS_TOKEN=//p' /data/aiops/aiops.env)
curl -sS "http://127.0.0.1:8095/diagnose?token=$TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"text":"...日志...","question":"根因是什么","model":"deepseek-r1:8b"}'
```

### 5.3 输出长什么样（实测节选）

```json
{
  "summary": "Pod 因内存不足被杀死并重启。",
  "impact": "webapp-backend 服务不可用，节点可能被 kubelet 驱逐",
  "likely_causes": ["内存限制过低", "JVM heap 配置过大", "内存泄漏"],
  "next_checks": [
    "kubectl describe pod webapp-backend-7c9f8d6b5f-x2k8p -n webapp",
    "kubectl top pod webapp-backend-7c9f8d6b5f-x2k8p -n webapp",
    "kubectl describe node pxe-boot-test-1"
  ],
  "urgency": "P2",
  "noise": false,
  "noise_reason": "非重复抖动"
}
```

`noise=true` 时表示可直接降噪（演练、已知维护、重复条目），`noise_reason` 给出依据；不确定时模型被要求给 `noise=false`，宁可人工看。

---

## 6. 模型选择的坑（重要）

| 现象 | 结论 |
| --- | --- |
| `deepseek-r1:8b` 的 `content` 为空、`thinking` 却很长 | R1 把 token 预算全花在思考上；`num_predict=600/900/1000` 都出现过整段被 thinking 吃光 |
| 加 `"think": false` | **无效**，R1 的模板不认这个开关 |
| 加 `"format": "json"` | **有效**，能强制产出 JSON；但仍会带 ```json 围栏，需要剥 |
| 输出英文 | prompt 里必须显式写「所有字符串用中文」，否则默认英文 |
| 用 `qwen2.5:7b-instruct` | 无 thinking，2–6 s 出中文 JSON，稳定性最好（当前默认） |

网关已内置兜底：`content` 为空且未显式指定预算时，自动把 `num_predict` 加到位（≤3000）重试一次；仍失败则返回 `parse_error` 并把原文放进 `raw`，不伪造结论。

---

## 7. 现在是「先模型、后钉钉」的主链路

Alertmanager 不再直接发给钉钉，而是全部投给网关，由网关研判后再推：

```
Alertmanager ──(receiver: aiops)──→ aiops-gateway
                                      ├─ 研判 OK → notify_verdict() → dingtalk-bridge → 钉钉（带结论）
                                      ├─ 判为噪声 → 只落库，不推（AIOPS_NOTIFY_NOISE=1 可改成照推）
                                      └─ 模型超时/解析失败 → forward_raw() 原样转发，告警不丢
```

两个开关（`aiops.env`）：

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `AIOPS_NOTIFY_NOISE` | `0` | 噪声告警要不要也推钉钉（1=推，但标注判定为噪声） |
| `AIOPS_NOTIFY_FALLBACK` | `1` | 模型故障时原样转发原始 AM 载荷 |

实测（2026-11-29）：

```
注入 critical → Alertmanager receivers: ['aiops']         ← 不再直发钉钉
网关: triaged noise=False urgency=P1 ms=4385
网关: notify ok: {"errcode": 0, "errmsg": "ok"}           ← 结论送达钉钉

把 AIOPS_MODEL 改成 bogus-model:latest 模拟模型故障：
网关: triage failed: HTTP Error 404
网关: fallback forward ok (llm-error): {"errcode": 0}     ← 原始告警照样进群
```

> 回切直连：网关整体挂掉时，把 `route.receiver` 改回 `dingtalk-ops` 并 reload 即可（receiver 定义还在）。

`AIOPS_NOTIFY_URL` 指向已有 `dingtalk-bridge`，网关把研判结论**按 Alertmanager 载荷格式**回推，bridge 用现成的 markdown 渲染进群——不用再写一套钉钉签名逻辑。

```bash
# /data/aiops/aiops.env
AIOPS_NOTIFY_URL=http://10.110.6.167:8080/webhook   # ns monitoring 的 dingtalk-bridge ClusterIP
```

推送内容（bridge 渲染后进群）：

| 字段 | 内容 |
| --- | --- |
| 标题 | `AI 研判：<原告警名>`（severity 沿用原值，图标 🔴/🟠/🔵） |
| 摘要 | 模型给的 `summary` |
| 说明 | 现象 / 影响 / 可能原因 / 下一步检查（编号命令）/ 紧急度 |

只推 `noise=false` 的条目；bridge 返回非 200 时网关只记 warning、不重试，避免把钉钉 20 条/分钟的配额刷爆。

### 7.1 曾经踩过：钉钉机器人开了 IP 白名单

```
钉钉返回 {"errcode":310000,"errmsg":"ip 不在白名单中;请联系群管理员设置机器人安全ip地址段"}
```

链路本身是通的：网关 → bridge 返回 500 → bridge 日志显示它确实把消息组好了、只是钉钉侧拒收。**这个问题不只是 AI 回推，现有 alertmanager→钉钉 的告警也会一起被拒**（当时 bridge 最近 60 条响应里 37 条是 310000）。

2026-11-29 由群管理员加上服务器出口 IP（`223.65.187.78`，移动/家宽出口，会漂）后实测：

```
{"errcode": 0, "errmsg": "ok"}        ← bridge 自测
notify ok: {"errcode": 0, ...}       ← 网关回推，研判完成到推送成功仅 0.2 s
```

若出口 IP 漂移导致再次 310000，两个修法（都在钉钉侧）：

1. **推荐**：机器人「安全设置」里取消 IP 白名单，只保留「加签」（`DINGTALK_SECRET` 已配好，bridge 自动算 sign），不用再维护出口 IP；
2. 白名单模式：同步更新出口 `223.65.187.78`（`curl -sS https://ifconfig.me` 可查当前值）。

自测一条即可验证通道：

```bash
curl -sS http://10.110.6.167:8080/webhook -H 'Content-Type: application/json' \
  -d '{"status":"firing","alerts":[{"status":"firing","labels":{"alertname":"钉钉通道自测","severity":"info","instance":"manual"},"annotations":{"summary":"自测","description":"看到这条说明白名单/加签已生效"},"startsAt":"2026-11-29T14:00:00+08:00"}]}'
```

---

## 8. 扩展方向（按性价比排序）

1. ~~告警回推~~（已实现，见第 7 节，钉钉 + 邮件双通道）。
2. **语义去重**：用 `bge-m3`（已在 Ollama）给告警文本做 embedding，同源告警聚类后再研判，进一步压 GPU 占用。
3. **日志主动巡检**：定时把 `kubectl logs --tail` 或 journal 的 ERROR 行批量送 `/diagnose`，异常才写库。
4. **接 Prometheus**：`/metrics` 已在，加一个 scrape job 就能看研判吞吐与失败率。
5. **入 K8s**：需要多副本/统一发布时再迁，注意 Pod 到 `192.168.200.1` 的可达性。

---

## 9. 与 HolmesGPT 的关系（2026-11-29 试跑结论）

HolmesGPT 是 Robusta 团队的**官方开源 AI 调查 agent**（不是脚本），定位就是「拿告警 → 自己调工具取证 → 出根因」。它能直接连 AlertManager：

```bash
holmes investigate alertmanager --alertmanager-url http://localhost:9093
```

本环境实测（装在 `/opt/holmes-venv`，`OLLAMA_API_BASE=http://192.168.200.1:11434`，pip 走清华源）：

| 模型 | 表现 | 结论 |
| --- | --- | --- |
| `qwen2.5:7b-instruct` | 调一次 `kubernetes_count`，然后**同一个工具连调 10 次**，最后吐「Move on to a different tool」，没有结论 | 不可用 |
| `qwen3:8b` | 思考链极长、jq 表达式写错 → 工具返回 `no_data` → 直接**编造**「pod-name-1/2/3」 | 不可用，且**有幻觉风险** |
| `qwen2.5:14b-instruct` | 工具选对、参数正确、结论与工具返回的 JSON 一致（`blackbox-exporter-78b98987c7-7grmc` 存在）；但输出啰嗦、开头混了一段泰语，单次 1–2 分钟 | 可用，但要人工复核 |

三条实践结论：

1. **7B/8B 不能跑 agent 模式**，只会死循环或编数据。这跟单轮 JSON 不一样——单轮任务模型只需输出 JSON，agent 需要连续的 function calling，小模型直接崩。
2. **14B 是本地跑 HolmesGPT 的底线**，32B 会更稳但显存/内存与延迟翻倍；官方文档也写着 "Ollama can be tricky, we recommend trying a hosted model first"。
3. **分工**：告警瞬时研判继续用现有单轮 JSON（2–6 s、格式固定、可回归），HolmesGPT 留给「人工发起、要多步取证」的深挖场景（值班同学在终端跑一句 `holmes ask`）。

试跑用的最小命令：

```bash
export PATH=/opt/holmes-venv/bin:$PATH
export OLLAMA_API_BASE=http://192.168.200.1:11434
holmes ask "检查 monitoring 命名空间里有没有 CrashLoopBackOff 的 Pod" \
  --model ollama_chat/qwen2.5:14b-instruct --max-steps 8
```

可用的 toolset 有：`kubernetes/core`、`kubernetes/logs`、`kubernetes/kube-prometheus-stack`、`bash`、`core_investigation`（`holmes toolset list` 自检，本环境 28 个里 6 个可用，其余因缺 `az/oc/cilium/hubble/docker` 或未配 token 被跳过）。加 `--max-steps` 限制步数，避免小模型无限循环烧 token。

---

## 10. 回滚

```bash
# 只停 AI 研判，不影响告警通知
systemctl disable --now aiops-gateway

# 撤掉 Alertmanager 的 AI 路由：改 manifests/monitoring/40-alertmanager.yaml
# 删除 aiops 子路由与 receiver → render/apply → reload
```

```bash
# 卸掉 HolmesGPT 试跑环境（不影响线上链路，它只是 CLI）
rm -rf /opt/holmes-venv
```

告警主链路（Alertmanager → dingtalk-bridge）不受影响：AI 路由是 `continue: true` 的旁路。
