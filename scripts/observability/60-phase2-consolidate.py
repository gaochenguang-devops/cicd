#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
阶段二：可观测栈按"职责单一"收敛（在 192.168.200.12 上执行）

目标架构
  - 日志：Filebeat → Logstash → ES → Kibana（唯一日志栈；Loki 下线）
  - 指标：Prometheus 只做抓取 + 规则计算 + 3 天本地缓冲；Grafana 只用 Thanos 一个数据源
  - 链路：OTel Collector 只收 traces → Jaeger（唯一 trace 后端；Tempo 下线）
  - 日志告警：ES 侧 es-alerts（替代原 Loki ruler 的 3 条规则）→ Alertmanager

子命令：snapshot | ds | otel | prom | rules | scale | esalerts | ilm | dash | check | all
每一步都幂等，可重复执行。
"""
import json
import os
import re
import subprocess
import sys
import time

NS = "monitoring"
BACKUP_DIR = "/root/phase2-backup-" + time.strftime("%H%M%S")

THANOS_DS = """apiVersion: 1
datasources:
  - name: Thanos
    uid: thanos-main
    type: prometheus
    access: proxy
    url: http://thanos-query.monitoring.svc.cluster.local:10902
    isDefault: true
    editable: false
    jsonData:
      timeInterval: 30s
      httpMethod: POST
"""

ES_DS = """apiVersion: 1
datasources:
  - name: Elasticsearch
    uid: es-main
    type: elasticsearch
    access: proxy
    url: http://elasticsearch.elk.svc.cluster.local:9200
    database: "k8s-logs-*"
    editable: false
    jsonData:
      esVersion: "8.15.3"
      timeField: "@timestamp"
      logMessageField: "message"
      logLevelField: ""
      maxConcurrentShardRequests: 5
"""

OTEL_CFG = """# OTel Collector —— 只做链路追踪（阶段二收敛后）
# 日志：已全部由 ELK（Filebeat → Logstash → ES）负责，本文件不再有 filelog / loki 出口
# 指标：已全部由 Prometheus 抓取（node-exporter / kube-state-metrics / cAdvisor / istio 等），
#       本文件不再有 hostmetrics / kubeletstats / prometheus 出口
receivers:
  # 应用侧接入口：应用按 OTLP 发到 otel-collector.monitoring:4317 / 4318
  otlp:
    protocols:
      grpc:
        endpoint: 0.0.0.0:4317
      http:
        endpoint: 0.0.0.0:4318

processors:
  memory_limiter:
    check_interval: 5s
    limit_mib: 300
    spike_limit_mib: 80

  # 给每个 span 补 k8s 元数据，Jaeger UI 里能直接看出是哪个 Pod 发的
  k8sattributes:
    auth_type: serviceAccount
    extract:
      metadata:
        - k8s.namespace.name
        - k8s.pod.name
        - k8s.pod.uid
        - k8s.container.name
        - k8s.node.name
        - k8s.deployment.name
    pod_association:
      - sources:
          - from: resource_attribute
            name: k8s.pod.uid
      - sources:
          - from: resource_attribute
            name: k8s.pod.ip
      - sources:
          - from: resource_attribute
            name: k8s.pod.name
          - from: resource_attribute
            name: k8s.namespace.name

  batch:
    timeout: 10s
    send_batch_size: 1000
    send_batch_max_size: 2000

exporters:
  # 唯一 trace 后端：Jaeger v2（OTLP gRPC 4317）
  # tls.insecure 必须写：Jaeger 的 OTLP 接收口没开 TLS
  # sending_queue 必须开：Jaeger 重启的几十秒里 span 先排队而不是丢
  otlp/jaeger:
    endpoint: jaeger.tracing.svc.cluster.local:4317
    tls:
      insecure: true
    timeout: 10s
    retry_on_failure:
      enabled: true
      initial_interval: 5s
      max_interval: 30s
    sending_queue:
      enabled: true
      queue_size: 5000

service:
  telemetry:
    logs:
      level: info
      encoding: json
    metrics:
      # 0.123 之后的老写法（level: detailed）已移除，改 readers/pull。
      # 这里把自身健康指标（otelcol_*）显式暴露在 0.0.0.0:8889：
      #   1) DaemonSet 的 liveness/readiness 探针就是打 8889/metrics，必须保留该口；
      #   2) default 的 127.0.0.1:8888 在 hostNetwork 下 Prometheus 抓不到。
      # 它只是自身健康指标（用于 TracePipelineBroken 判定），不是业务指标采集。
      readers:
        - pull:
            exporter:
              prometheus:
                host: 0.0.0.0
                port: 8889
  pipelines:
    traces:
      receivers: [otlp]
      processors: [memory_limiter, k8sattributes, batch]
      exporters: [otlp/jaeger]
"""

ES_ALERTS_APP = r'''#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""ES 日志告警：把原本 Loki ruler 的 3 条日志规则搬到 ELK 侧。

为什么不是 Kibana 告警：Kibana 的规则功能要 Platinum 许可（试用期过后失效），
本环境是 basic，所以用这个 60 行的轮询器直接查 ES 的 _count，把结果推给 Alertmanager。
好处：告警出口、抑制、静默、钉钉/邮件全都复用现有 AM 链路，不用第二套通知系统。
"""
import json
import os
import time
import urllib.request
import urllib.error

ES = os.environ.get("ES_URL", "http://elasticsearch.elk.svc.cluster.local:9200")
INDEX = os.environ.get("ES_INDEX", "k8s-logs-*")
AM = os.environ.get("AM_URL", "http://alertmanager.monitoring.svc.cluster.local:9093")
INTERVAL = int(os.environ.get("INTERVAL", "30"))

# window: 查询回看窗口（秒）；threshold: 超过多少条才告警
RULES = [
    {
        "alert": "ContainerOOMKilled",
        "severity": "critical",
        "window": 300,
        "threshold": 0,
        "query": {"match_phrase": {"message": "OOMKilled"}},
        "summary": "容器日志出现 OOMKilled",
        "description": "5 分钟内日志出现 OOMKilled：查 limit 与堆配置，先看 kubectl describe pod 的 Last State。",
    },
    {
        "alert": "AppPanicBurst",
        "severity": "warning",
        "window": 120,
        "threshold": 3,
        "query": {"query_string": {"query": "message:(\"panic:\" OR FATAL OR \"segmentation fault\")"}},
        "summary": "应用 panic / FATAL 日志突增",
        "description": "2 分钟内 panic / FATAL / 段错误超过 3 条，通常是代码缺陷或依赖崩溃，去 Kibana 按 kubernetes.pod.name 过滤看栈。",
    },
    {
        "alert": "UpstreamConnRefused",
        "severity": "warning",
        "window": 300,
        "threshold": 10,
        "query": {"query_string": {"query": "message:(\"connection refused\" OR \"no such host\")"}},
        "summary": "上游连接被拒 / DNS 解析失败",
        "description": "5 分钟内 connection refused / no such host 超过 10 条：对端没起来或 Service/DNS 配错。",
    },
]


def http(method, url, body=None, timeout=10):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    if data:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read().decode()


def count(rule):
    q = {
        "query": {
            "bool": {
                "filter": [
                    {"range": {"@timestamp": {"gte": "now-%ds" % rule["window"]}}},
                    rule["query"],
                ]
            }
        }
    }
    out = json.loads(http("POST", "%s/%s/_count" % (ES, INDEX), q))
    return int(out.get("count", 0))


def push(rule, firing, value, state):
    labels = {
        "alertname": rule["alert"],
        "severity": rule["severity"],
        "source": "elk",
        "job": "es-alerts",
    }
    alert = {
        "labels": labels,
        "annotations": {
            "summary": rule["summary"],
            "description": rule["description"],
            "value": str(value),
        },
    }
    if not firing:
        # 恢复：同一个 labels 集合 + endsAt 过去时间，AM 会把这条标成 resolved
        alert["endsAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 60))
    http("POST", AM + "/api/v2/alerts", [alert])
    print("push %s firing=%s value=%s state=%s" % (rule["alert"], firing, value, state), flush=True)


def main():
    state = {}
    while True:
        for rule in RULES:
            try:
                n = count(rule)
                firing = n > rule["threshold"]
                prev = state.get(rule["alert"])
                if firing or prev:
                    push(rule, firing, n, "firing" if firing else "resolved")
                state[rule["alert"]] = firing
            except Exception as e:  # 单条规则失败不影响其它规则
                print("rule %s error: %s" % (rule["alert"], e), flush=True)
        time.sleep(INTERVAL)


if __name__ == "__main__":
    main()
'''

ES_ALERTS_DEPLOY = """apiVersion: v1
kind: ConfigMap
metadata:
  name: es-alerts-src
  namespace: monitoring
data:
  app.py: |
%s
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: es-alerts
  namespace: monitoring
  labels: {app: es-alerts}
spec:
  replicas: 1
  selector:
    matchLabels: {app: es-alerts}
  template:
    metadata:
      labels: {app: es-alerts}
    spec:
      containers:
        - name: es-alerts
          image: harbor.corp.local/library/python:3.11-alpine
          command: ["python", "/app/app.py"]
          env:
            - name: ES_URL
              value: http://elasticsearch.elk.svc.cluster.local:9200
            - name: AM_URL
              value: http://alertmanager.monitoring.svc.cluster.local:9093
            - name: INTERVAL
              value: "30"
          resources:
            requests: {cpu: 10m, memory: 32Mi}
            limits: {cpu: 100m, memory: 96Mi}
          volumeMounts:
            - {name: src, mountPath: /app}
      volumes:
        - name: src
          configMap:
            name: es-alerts-src
"""


def sh(cmd, check=True):
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if check and p.returncode != 0:
        print("FAIL: %s\n%s" % (cmd, p.stderr.strip()))
        sys.exit(1)
    return p.stdout


def kget(cm, key=None):
    j = json.loads(sh("kubectl -n %s get cm %s -o json" % (NS, cm)))
    d = j["data"]
    return d[key] if key else d


def kset(cm, data, backup=True):
    """整份替换 CM 的 data（保留其它元数据字段）"""
    if backup:
        sh("mkdir -p %s && kubectl -n %s get cm %s -o yaml > %s/%s.yaml" % (BACKUP_DIR, NS, cm, BACKUP_DIR, cm))
    cur = json.loads(sh("kubectl -n %s get cm %s -o json" % (NS, cm)))
    cur["data"] = data
    for k in ("resourceVersion", "uid", "creationTimestamp", "managedFields"):
        cur["metadata"].pop(k, None)
    # 用 replace 而不是 apply：apply 是合并语义，data 里被删掉的 key（如 tempo.yaml）不会消失；
    # replace 是整对象替换，才能保证"只剩这几个 key"。
    p = subprocess.run("kubectl replace -f -", shell=True, input=json.dumps(cur), text=True, capture_output=True)
    if p.returncode != 0:
        p = subprocess.run("kubectl apply -f -", shell=True, input=json.dumps(cur), text=True, capture_output=True)
    if p.returncode != 0:
        print("FAIL apply %s: %s" % (cm, p.stderr))
        sys.exit(1)
    print("applied %s (%d keys)" % (cm, len(data)))


def step_snapshot():
    sh("mkdir -p %s" % BACKUP_DIR)
    for cm in ("grafana-datasource", "otel-collector-config", "prometheus-config", "prometheus-rules", "grafana-dashboards"):
        sh("kubectl -n %s get cm %s -o yaml > %s/%s.yaml" % (NS, cm, BACKUP_DIR, cm))
    sh("kubectl -n %s get deploy prometheus -o yaml > %s/deploy-prometheus.yaml" % (NS, BACKUP_DIR))
    print("backup -> %s" % BACKUP_DIR)


def step_ds():
    kset("grafana-datasource", {"thanos.yaml": THANOS_DS, "elasticsearch.yaml": ES_DS})
    print("data sources: thanos-main(default) + es-main; prom/loki/tempo 已移除")


def step_otel():
    kset("otel-collector-config", {"config.yaml": OTEL_CFG})
    sh("kubectl -n %s rollout restart ds/otel-collector" % NS)
    sh("kubectl -n %s rollout status ds/otel-collector --timeout=120s" % NS)


def step_prom():
    cfg = kget("prometheus-config", "prometheus.yml")
    # 1) 去掉 loki / tempo 两个 job（Loki、Tempo 已下线）
    for name in ("loki", "tempo"):
        pat = re.compile(r"  - job_name: %s\n(?:    .*\n|\n)*?(?=  - job_name: |  # |\Z)" % name)
        cfg2 = pat.sub("", cfg, count=1)
        if cfg2 == cfg:
            print("warn: job %s 未找到（可能已删）" % name)
        cfg = cfg2
    # 2) otel-collector 抓取口固定 8889（自身 telemetry 口；8888 只监听 127.0.0.1，hostNetwork 下抓不到）
    if "port: 8888" in cfg:
        cfg = cfg.replace("port: 8888", "port: 8889")
        cfg = cfg.replace(
            "    # Collector 的指标本身已带 cluster 标签",
            "    # 阶段二后 Collector 只做 traces，8889 暴露的是它自身的 telemetry（service.telemetry.metrics.readers），\n"
            "    # 只用于 TracePipelineBroken 判定，不含业务指标。\n"
            "    # Collector 的指标本身已带 cluster 标签",
        )
    got = kget("prometheus-config")
    got["prometheus.yml"] = cfg
    kset("prometheus-config", got, backup=False)

    # 3) 本地保留 7d → 3d（长期存储交给 Thanos，本地只做缓冲与告警计算）
    dep = json.loads(sh("kubectl -n %s get deploy prometheus -o json" % NS))
    args = dep["spec"]["template"]["spec"]["containers"][0]["args"]
    changed = False
    for i, a in enumerate(args):
        if a.startswith("--storage.tsdb.retention.time="):
            if a != "--storage.tsdb.retention.time=3d":
                args[i] = "--storage.tsdb.retention.time=3d"
                changed = True
    if changed:
        body = {"spec": {"template": {"spec": {"containers": [{"name": "prometheus", "args": args}]}}}}
        sh("kubectl -n %s patch deploy prometheus --type=strategic -p '%s'" % (NS, json.dumps(body)))
        print("retention -> 3d（Thanos 保存长期）")
    else:
        print("retention 已是 3d")


def step_rules():
    rules = kget("prometheus-rules")
    key = "corp-rules.yml"
    txt = rules[key]
    for name in ("LokiDown", "TempoDown"):
        pat = re.compile(r"      - alert: %s\n(?:        .*\n|\n)*?(?=      - alert: |      # |\n\S|\Z)" % name)
        txt2 = pat.sub("", txt, count=1)
        if txt2 == txt:
            print("warn: 规则 %s 未找到" % name)
        txt = txt2
    txt = txt.replace(
        "Jaeger UI 不可用时仍可从 Grafana/Tempo 查链路，所以定为 warning。",
        "当前 Jaeger 是唯一的 trace 后端（Tempo 已于阶段二下线），所以它挂了等于链路查询全断；仍保留 warning 以免和业务故障抢主告警位。",
    )
    rules[key] = txt
    kset("prometheus-rules", rules, backup=False)
    open("/tmp/check-rules.yml", "w").write(txt)


def step_scale():
    for d in ("loki", "tempo"):
        sh("kubectl -n %s scale deploy/%s --replicas=0" % (NS, d), check=False)
        sh("kubectl -n %s delete svc %s --ignore-not-found" % (NS, d), check=False)
        print("%s -> 0 副本，Service 已删（PVC/CM 保留，可回滚）" % d)


def step_esalerts():
    body = ES_ALERTS_DEPLOY % "\n".join("    " + l if l else "" for l in ES_ALERTS_APP.splitlines())
    p = subprocess.run("kubectl apply -f -", shell=True, input=body, text=True, capture_output=True)
    print(p.stdout.strip() or p.stderr.strip())
    sh("kubectl -n %s rollout status deploy/es-alerts --timeout=120s" % NS)


def step_ilm():
    body = json.dumps({
        "policy": {
            "phases": {
                "hot": {"min_age": "0ms", "actions": {"rollover": {"max_age": "30d", "max_primary_shard_size": "50gb"}}},
                "warm": {"min_age": "2d", "actions": {"shrink": {"number_of_shards": 1, "allow_write_after_shrink": False},
                                                     "forcemerge": {"max_num_segments": 1}}},
                "cold": {"min_age": "30d", "actions": {}},
                "delete": {"min_age": "90d", "actions": {"delete": {"delete_searchable_snapshot": True}}},
            }
        }
    })
    sh("kubectl -n elk exec elasticsearch-0 -- curl -s -XPUT 'localhost:9200/_ilm/policy/365-days@lifecycle' "
       "-H 'Content-Type: application/json' -d '%s'" % body.replace("'", "'\"'\"'"))
    print("ILM delete 365d -> 90d（审计够用，单节点盘吃不了一年）")


def step_dash():
    d = kget("grafana-dashboards")
    # 1) otel-infrastructure 整张看板下线：它画的全是 hostmetrics/kubeletstats 指标，
    #    OTel 不再采指标后这张板子没有数据源；节点/容器视角已由 node-exporter-full 与 k8s-prod-overview 覆盖
    if "otel-infrastructure.json" in d:
        del d["otel-infrastructure.json"]
        print("deleted dashboard otel-infrastructure.json")
    # 2) home-overview 的日志面板：Loki → Elasticsearch
    if "home-overview.json" in d:
        h = d["home-overview.json"]
        h = h.replace('"query": "loki"', '"query": "elasticsearch"')
        h = h.replace('"text": "Loki"', '"text": "Elasticsearch"')
        h = h.replace('"value": "loki-main"', '"value": "es-main"')
        h = h.replace('"type": "loki",\n            "uid": "${logs_ds}"', '"type": "elasticsearch",\n            "uid": "${logs_ds}"')
        h = h.replace('"type": "loki"', '"type": "elasticsearch"')
        d["home-overview.json"] = h
    kset("grafana-dashboards", d, backup=False)
    sh("kubectl -n %s rollout restart deploy/grafana" % NS, check=False)


def step_check():
    time.sleep(5)
    print("== grafana datasources ==")
    sh("kubectl -n %s logs deploy/grafana --tail=120 | grep -i 'inserting datasource' | tail -5" % NS, check=False)
    print("== otel logs ==")
    sh("kubectl -n %s logs ds/otel-collector --tail=8" % NS, check=False)
    print("== loki/tempo replicas ==")
    sh("kubectl -n %s get deploy loki tempo" % NS, check=False)
    print("== es-alerts ==")
    sh("kubectl -n %s logs deploy/es-alerts --tail=10" % NS, check=False)


STEPS = {
    "snapshot": step_snapshot,
    "ds": step_ds,
    "otel": step_otel,
    "prom": step_prom,
    "rules": step_rules,
    "scale": step_scale,
    "esalerts": step_esalerts,
    "ilm": step_ilm,
    "dash": step_dash,
    "check": step_check,
}

if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "check"
    if cmd == "all":
        for name in ("snapshot", "ds", "otel", "prom", "rules", "esalerts", "ilm", "scale", "dash"):
            print("\n### %s" % name)
            STEPS[name]()
    else:
        STEPS[cmd]()