#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
阶段一可观测性优化（A~E），幂等，可重复执行。

  python3 50-stage1-quickwins.py a     # Grafana 接 Thanos 数据源
  python3 50-stage1-quickwins.py b     # 裁 apiserver 直方图桶
  python3 50-stage1-quickwins.py c     # Loki 开 ruler + 三条日志告警
  python3 50-stage1-quickwins.py de    # 告警第二通道 + Watchdog 心跳
  python3 50-stage1-quickwins.py check # 只看现状

在服务器上以 root 执行（需要 kubectl）。

!! 历史脚本，`de` 子命令**不要再跑**：2026-12-14 起企业微信通道（wechat-bridge /
   wechat-ops 子路由 / receiver）已整体删除，`de` 会把 wechat-ops 路由写回去，
   Alertmanager 找不到 receiver 会拒绝加载配置。现行配置见
   manifests/monitoring/40-alertmanager.yaml。
"""
import json
import subprocess
import sys
import time

NS = "monitoring"


def run(args, check=True):
    p = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and p.returncode != 0:
        print(p.stdout + p.stderr)
        raise SystemExit("FAILED: " + " ".join(args))
    # kubectl exec 会把 `Defaulted container ...` 打到 stderr，别混进 JSON
    return p.stdout


def kget(kind, name, ns=NS):
    return json.loads(run(["kubectl", "-n", ns, "get", kind, name, "-o", "json"]))


def patch_cm(name, key, value):
    run(["kubectl", "-n", NS, "patch", "cm", name, "--type", "merge",
         "-p", json.dumps({"data": {key: value}})])


def rollout(deploy):
    run(["kubectl", "-n", NS, "rollout", "restart", "deploy/" + deploy])
    run(["kubectl", "-n", NS, "rollout", "status", "deploy/" + deploy, "--timeout=180s"])


def prom_query(q):
    out = run(["kubectl", "-n", NS, "exec", "deploy/prometheus", "-c", "prometheus", "--",
               "wget", "-qO-", "http://localhost:9090/api/v1/query?query=" + q])
    return json.loads(out[out.index("{"):])["data"]["result"]


def head_series():
    r = prom_query("prometheus_tsdb_head_series")
    return float(r[0]["value"][1]) if r else 0


# ---------------------------------------------------------------- A
THANOS_DS = """apiVersion: 1
datasources:
  # 与 prom-main 同源（同一份 Prometheus 数据，只是 Thanos 侧多了 compaction 后的历史块），
  # 区别在时间范围：prom-main 只有 7 天热数据，thanos-main 能查到 90 天。
  # 不直接替换 prom-main，是为了让"看最近 6 小时"的看板继续走快查询。
  - name: Thanos
    uid: thanos-main
    type: prometheus
    access: proxy
    url: http://thanos-query.monitoring.svc.cluster.local:10902
    editable: false
    jsonData:
      timeInterval: 30s
      httpMethod: POST
"""


def step_a():
    print("== A. Grafana 接 Thanos")
    patch_cm("grafana-datasource", "thanos.yaml", THANOS_DS)
    rollout("grafana")
    time.sleep(6)
    logs = run(["kubectl", "-n", NS, "logs", "deploy/grafana", "--tail=300"], check=False)
    hit = [l for l in logs.splitlines() if "hanos" in l]
    print("\n".join(hit[-4:]) if hit else "(日志未见 Thanos，检查 provisioning)")


# ---------------------------------------------------------------- B
DROP_BUCKETS = "0\\.005|0\\.025|0\\.05|1\\.25|1\\.5|2|3|4|6|8|10|15|20|30|45|60"
MARK = "0\\.005|0\\.025"
HISTOGRAMS = [
    "apiserver_request_duration_seconds_bucket",
    "apiserver_request_sli_duration_seconds_bucket",
    "etcd_request_duration_seconds_bucket",
]
NEW_RULES = "".join(
    "      # %s：只留 0.1/0.2/0.4/0.6/0.8/1/5/+Inf，其余桶对单节点没有判断价值\n"
    "      - source_labels: [__name__, le]\n"
    "        regex: '%s;(%s)'\n"
    "        action: drop\n" % (m, m, DROP_BUCKETS)
    for m in HISTOGRAMS
)


def step_b():
    print("== B. 裁 apiserver 直方图桶")
    y = kget("cm", "prometheus-config")["data"]["prometheus.yml"]
    if MARK in y:
        print("已裁过，跳过写入")
    else:
        start = y.index("job_name: kube-apiserver")
        end = y.index("job_name:", start + 10)
        block = y[start:end]
        anchor = "        action: drop\n"
        idx = block.rindex(anchor) + len(anchor)
        block = block[:idx] + NEW_RULES + block[idx:]
        y = y[:start] + block + y[end:]
        patch_cm("prometheus-config", "prometheus.yml", y)
        print("已写入 CM，等 kubelet 同步（70s）")

    print("改前序列: %d" % head_series())
    time.sleep(70)
    print("Pod 内命中新规则行数: " +
          run(["kubectl", "-n", NS, "exec", "deploy/prometheus", "--",
               "grep", "-c", "-F", MARK, "/etc/prometheus/prometheus.yml"],
              check=False).strip())

    print(run(["kubectl", "-n", NS, "exec", "deploy/prometheus", "--",
               "promtool", "check", "config", "/etc/prometheus/prometheus.yml"],
              check=False).strip()[-300:])

    run(["kubectl", "-n", NS, "exec", "deploy/prometheus", "--",
         "wget", "-qO-", "--post-data=", "http://localhost:9090/-/reload"], check=False)
    time.sleep(8)
    cfg = json.loads(run(["kubectl", "-n", NS, "exec", "deploy/prometheus", "--",
                          "wget", "-qO-", "http://localhost:9090/api/v1/status/config"]))["data"]["yaml"]
    if MARK in cfg:
        print("reload 已生效")
    else:
        print("reload 未生效，重启 Pod")
        rollout("prometheus")


# ---------------------------------------------------------------- C
RULER_BLOCK = """
# Loki 只存日志不求值；没有这一段就永远不会产生日志告警（2026-12-13 补）
ruler:
  storage:
    type: local
    local:
      # 只读 CM 挂载点，规则文件由 loki-rules 提供
      directory: /etc/loki/rules
  # 求值过程的临时文件必须落可写卷（PVC /loki）
  rule_path: /loki/rules-temp
  alertmanager_url: http://alertmanager.monitoring.svc.cluster.local:9093
  enable_api: true
  ring:
    kvstore:
      store: inmemory
"""

LOG_RULES = """groups:
  - name: corp-logs
    interval: 1m
    rules:
      # 容器被内核 OOM kill：指标侧只能看到 restart 计数 +1，看不到原因
      - alert: ContainerOOMKilled
        expr: |
          sum by (namespace, pod) (count_over_time({namespace=~".+"} |= "OOMKilled" [5m])) > 0
        for: 1m
        labels:
          severity: critical
        annotations:
          summary: "{{ $labels.namespace }}/{{ $labels.pod }} 发生 OOMKilled"
          description: "5 分钟内日志出现 OOMKilled；查 limit 与堆配置，别只看 restart 次数。"

      # 崩溃类关键字：panic / FATAL / 段错误
      - alert: AppPanicBurst
        expr: |
          sum by (namespace) (count_over_time({namespace=~".+"} |~ `(?i)panic:|FATAL|segmentation fault` [5m])) > 3
        for: 2m
        labels:
          severity: warning
        annotations:
          summary: "{{ $labels.namespace }} 5 分钟内出现 {{ $value }} 条崩溃类日志"
          description: "按 namespace 聚合的 panic/FATAL；用 Grafana Explore 打开该 ns 的 Loki 日志定位 Pod。"

      # 下游不可达：连接拒绝 / DNS 解析失败
      - alert: UpstreamConnRefused
        expr: |
          sum by (namespace) (count_over_time({namespace=~".+"} |~ `(?i)connection refused|no such host` [5m])) > 10
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "{{ $labels.namespace }} 5 分钟内 {{ $value }} 条连接拒绝/域名解析失败"
          description: "先确认是目标 Service 没 Endpoints，还是 NetworkPolicy/网关挡了。"
"""


def step_c():
    print("== C. Loki 开 ruler + 三条日志告警")
    cfg = kget("cm", "loki-config")["data"]["loki.yaml"]
    if "ruler:" in cfg:
        print("ruler 段已存在，跳过")
    else:
        patch_cm("loki-config", "loki.yaml", cfg.rstrip() + "\n" + RULER_BLOCK)
        print("ruler 段已写入 loki-config")

    exists = subprocess.run(
        ["kubectl", "-n", NS, "get", "cm", "loki-rules"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    if exists:
        patch_cm("loki-rules", "corp-logs.yml", LOG_RULES)
    else:
        run(["kubectl", "-n", NS, "create", "cm", "loki-rules",
             "--from-literal=corp-logs.yml=" + LOG_RULES])
    print("loki-rules CM 就绪")

    dep = kget("deploy", "loki")
    spec = dep["spec"]["template"]["spec"]
    if not any(v.get("name") == "rules" for v in spec["volumes"]):
        spec["volumes"].append({
            "name": "rules",
            "configMap": {
                "name": "loki-rules",
                "defaultMode": 420,
                "items": [{"key": "corp-logs.yml", "path": "fake/corp-logs.yml"}],
            },
        })
        spec["containers"][0].setdefault("volumeMounts", []).append(
            {"name": "rules", "mountPath": "/etc/loki/rules", "readOnly": True})
        run(["kubectl", "-n", NS, "patch", "deploy", "loki", "--type", "strategic",
             "-p", json.dumps({"spec": {"template": {"spec": spec}}})])
        print("deployment 已挂载 /etc/loki/rules")

    rollout("loki")
    time.sleep(8)
    print(run(["kubectl", "-n", NS, "logs", "deploy/loki", "--tail=12"], check=False))
    print("规则接口输出：")
    print(run(["kubectl", "-n", NS, "exec", "deploy/loki", "--", "wget", "-qO-",
               "http://localhost:3100/loki/api/v1/rules"], check=False)[:800])


# ---------------------------------------------------------------- D/E
WATCHDOG_GROUP = """
  # 心跳：常 firing，用来证明「规则求值 → AM → bridge → 群」整条链路没断。
  - name: corp-heartbeat
    rules:
      - alert: Watchdog
        expr: vector(1)
        labels:
          severity: none
        annotations:
          summary: "告警链路心跳（本告警应长期 firing）"
          description: "每小时应收到一次；超过 2 小时没有，说明 Alertmanager/bridge/企业微信之间有断点。"
"""

ROUTE_OLD = """  routes:
    # critical 独立节奏：10s 就送 AI，30 分钟复报
    - matchers: ['severity="critical"']
      receiver: dingtalk-ops
      group_wait: 10s
      repeat_interval: 30m
"""

ROUTE_NEW = """  routes:
    # 心跳单独走企业微信：它常 firing，混进业务群会淹没真告警
    - matchers: ['alertname="Watchdog"']
      receiver: wechat-ops
      group_wait: 5s
      group_interval: 5m
      repeat_interval: 1h

    # critical：钉钉 + 企业微信都发。continue: true 让匹配继续往下走，
    # 少了它第二个 critical 路由永远轮不到（Alertmanager 默认首个命中即停）。
    - matchers: ['severity="critical"']
      receiver: dingtalk-ops
      group_wait: 10s
      repeat_interval: 30m
      continue: true
    - matchers: ['severity="critical"']
      receiver: wechat-ops
      group_wait: 10s
      repeat_interval: 30m
"""


def step_de():
    print("== D. 第二通道（企业微信）")
    am = kget("cm", "alertmanager-config")["data"]["alertmanager.yml"]
    if 'alertname="Watchdog"' in am:
        print("AM 路由已存在，跳过")
    else:
        if ROUTE_OLD not in am:
            raise SystemExit("AM 路由锚点不匹配，人工确认后再跑")
        patch_cm("alertmanager-config", "alertmanager.yml", am.replace(ROUTE_OLD, ROUTE_NEW))
        print("AM 路由已更新（Watchdog → 企业微信；critical → 双发）")

    print("== E. Watchdog 心跳规则")
    rules = kget("cm", "prometheus-rules")["data"]["corp-rules.yml"]
    if "corp-heartbeat" in rules:
        print("规则已存在，跳过")
    else:
        patch_cm("prometheus-rules", "corp-rules.yml", rules.rstrip() + "\n" + WATCHDOG_GROUP)
        print("规则已写入 prometheus-rules")

    time.sleep(45)
    print(run(["kubectl", "-n", NS, "exec", "deploy/prometheus", "--",
               "promtool", "check", "rules", "/etc/prometheus/rules/corp-rules.yml"],
              check=False).strip()[-300:])
    run(["kubectl", "-n", NS, "exec", "deploy/prometheus", "--",
         "wget", "-qO-", "--post-data=", "http://localhost:9090/-/reload"], check=False)
    run(["kubectl", "-n", NS, "exec", "deploy/alertmanager", "--",
         "wget", "-qO-", "--post-data=", "http://localhost:9093/-/reload"], check=False)
    time.sleep(25)
    alerts = run(["kubectl", "-n", NS, "exec", "deploy/alertmanager", "--",
                  "wget", "-qO-", "http://localhost:9093/api/v2/alerts"], check=False)
    print("AM 里已有 Watchdog: %s" % ("是" if "Watchdog" in alerts else "否（再等 30s）"))
    print("企微桥日志：")
    print(run(["kubectl", "-n", NS, "logs", "deploy/wechat-bridge", "--tail=6"], check=False))


# ---------------------------------------------------------------- check
def check():
    print("序列 total: %d" % head_series())
    for q in ("apiserver_request_duration_seconds_bucket",
              "etcd_request_duration_seconds_bucket"):
        r = prom_query("count(count by (le) (%s))" % q)
        print("%s 桶数: %s" % (q, r[0]["value"][1] if r else "?"))
    rules = json.loads(run(["kubectl", "-n", NS, "exec", "deploy/prometheus", "--",
                            "wget", "-qO-", "http://localhost:9090/api/v1/rules"]))
    n = sum(len(g["rules"]) for g in rules["data"]["groups"])
    print("Prometheus 规则条数: %d（组 %d）" % (n, len(rules["data"]["groups"])))
    alerts = run(["kubectl", "-n", NS, "exec", "deploy/alertmanager", "--",
                  "wget", "-qO-", "http://localhost:9093/api/v2/alerts"], check=False)
    print("AM 告警条数: %d" % alerts.count('"alertname"'))
    print("10 分钟通知失败速率:", prom_query("sum(rate(alertmanager_notifications_failed_total[10m]))"))


if __name__ == "__main__":
    action = sys.argv[1] if len(sys.argv) > 1 else "check"
    {"a": step_a, "b": step_b, "c": step_c, "de": step_de, "check": check}[action]()
    print("== done:", action)

