#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
阶段二：把线上收敛结果同步回仓库清单（manifests/monitoring/）。

幂等。只做五件事：
  1. 60-otel-collector.yaml：config.yaml 换成 traces-only（与线上一致）
  2. 30-prometheus.yaml：删 loki / tempo 两个 job，retention 7d -> 3d
  3. 31-corp-rules.yaml：删 LokiDown / TempoDown，改 JaegerDown 描述
  4. 61-loki.yaml / 62-tempo.yaml：replicas 0（下线但保留清单，便于回滚）
  5. dashboards/：删 otel-infrastructure.json，home-overview.json 的 Loki 面板改 Elasticsearch
  6. 生成 63-es-alerts.yaml（ES 侧日志告警）

用法（在仓库根目录）：
    python scripts/observability/62-sync-phase2-manifests.py
    python scripts/observability/62-sync-phase2-manifests.py --check   # 只报告会改什么
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
MON = os.path.join(ROOT, "manifests", "monitoring")
DASH = os.path.join(MON, "dashboards")
DRY = "--check" in sys.argv

OTEL_BLOCK = """  config.yaml: |
    # ── 阶段二（2026-12-13）收敛：Collector 只做链路追踪 ──
    # 日志：ELK（Filebeat → Logstash → ES）全权负责，这里不再有 filelog / loki 出口
    # 指标：Prometheus 抓取（node-exporter / kube-state-metrics / cAdvisor / istio 等），
    #       这里不再有 hostmetrics / kubeletstats / prometheus 出口
    receivers:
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
      # tls.insecure：Jaeger 的 OTLP 接收口没开 TLS；sending_queue：Jaeger 重启期间不丢 span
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
          # 0.123 之后旧的 level: detailed 已移除，改 readers/pull。
          # 显式绑 0.0.0.0:8889：1) DaemonSet 探针就是打 8889/metrics；
          # 2) 默认的 127.0.0.1:8888 在 hostNetwork 下 Prometheus 抓不到。
          # 这里只暴露自身健康指标（otelcol_*），用于 TracePipelineBroken 判定。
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

ES_ALERTS = """# ES 侧日志告警（阶段二新增）
# 背景：Kibana 的告警规则要 Platinum 许可，本环境是 basic；Loki 下线后，
#      原来 Loki ruler 的三条日志规则（OOMKilled / panic / connection refused）搬到这里，
#      用 40 行 Python 轮询 ES 的 _count，结果推给 Alertmanager，复用现有钉钉+邮件链路。
apiVersion: v1
kind: ConfigMap
metadata:
  name: es-alerts-src
  namespace: monitoring
  labels:
    app: es-alerts
data:
  app.py: |
    #!/usr/bin/env python3
    # -*- coding: utf-8 -*-
    \"\"\"ES 日志告警轮询器：查 ES _count -> 推 Alertmanager /api/v2/alerts。\"\"\"
    import json
    import os
    import time
    import urllib.request

    ES = os.environ.get("ES_URL", "http://elasticsearch.elk.svc.cluster.local:9200")
    INDEX = os.environ.get("ES_INDEX", "k8s-logs-*")
    AM = os.environ.get("AM_URL", "http://alertmanager.monitoring.svc.cluster.local:9093")
    INTERVAL = int(os.environ.get("INTERVAL", "30"))

    RULES = [
        {"alert": "ContainerOOMKilled", "severity": "critical", "window": 300, "threshold": 0,
         "query": {"match_phrase": {"message": "OOMKilled"}},
         "summary": "容器日志出现 OOMKilled",
         "description": "5 分钟内日志出现 OOMKilled：查 limit 与堆配置，先看 kubectl describe pod 的 Last State。"},
        {"alert": "AppPanicBurst", "severity": "warning", "window": 120, "threshold": 3,
         "query": {"query_string": {"query": "message:(\\"panic:\\" OR FATAL OR \\"segmentation fault\\")"}},
         "summary": "应用 panic / FATAL 日志突增",
         "description": "2 分钟内 panic / FATAL / 段错误超过 3 条，去 Kibana 按 kubernetes.pod.name 过滤看栈。"},
        {"alert": "UpstreamConnRefused", "severity": "warning", "window": 300, "threshold": 10,
         "query": {"query_string": {"query": "message:(\\"connection refused\\" OR \\"no such host\\")"}},
         "summary": "上游连接被拒 / DNS 解析失败",
         "description": "5 分钟内 connection refused / no such host 超过 10 条：对端没起来或 Service/DNS 配错。"},
    ]

    def http(method, url, body=None, timeout=10):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        if data:
            req.add_header("Content-Type", "application/json")
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.read().decode()

    def count(rule):
        q = {"query": {"bool": {"filter": [
            {"range": {"@timestamp": {"gte": "now-%ds" % rule["window"]}}},
            rule["query"]]}}}
        return int(json.loads(http("POST", "%s/%s/_count" % (ES, INDEX), q)).get("count", 0))

    def push(rule, firing, value):
        alert = {"labels": {"alertname": rule["alert"], "severity": rule["severity"],
                            "source": "elk", "job": "es-alerts"},
                 "annotations": {"summary": rule["summary"], "description": rule["description"],
                                 "value": str(value)}}
        if not firing:
            alert["endsAt"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 60))
        http("POST", AM + "/api/v2/alerts", [alert])
        print("push %s firing=%s value=%s" % (rule["alert"], firing, value), flush=True)

    def main():
        state = {}
        while True:
            for rule in RULES:
                try:
                    n = count(rule)
                    firing = n > rule["threshold"]
                    if firing or state.get(rule["alert"]):
                        push(rule, firing, n)
                    state[rule["alert"]] = firing
                except Exception as e:
                    print("rule %s error: %s" % (rule["alert"], e), flush=True)
            time.sleep(INTERVAL)

    if __name__ == "__main__":
        main()
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: es-alerts
  namespace: monitoring
  labels:
    app: es-alerts
spec:
  replicas: 1
  selector:
    matchLabels:
      app: es-alerts
  template:
    metadata:
      labels:
        app: es-alerts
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
            requests:
              cpu: 10m
              memory: 32Mi
            limits:
              cpu: 100m
              memory: 96Mi
          volumeMounts:
            - name: src
              mountPath: /app
      volumes:
        - name: src
          configMap:
            name: es-alerts-src
"""


def drop_block(s, marker):
    """按缩进删除一个 YAML 块（块头匹配 marker，块体是其下更深缩进的行）。"""
    lines = s.split("\n")
    out = []
    i = 0
    while i < len(lines):
        line = lines[i]
        if re.match(marker, line):
            indent = len(line) - len(line.lstrip(" "))
            i += 1
            while i < len(lines):
                l = lines[i]
                if l.strip() == "":
                    j = i
                    while j < len(lines) and lines[j].strip() == "":
                        j += 1
                    if j < len(lines) and (len(lines[j]) - len(lines[j].lstrip(" "))) > indent:
                        i = j
                        continue
                    break
                if (len(l) - len(l.lstrip(" "))) > indent:
                    i += 1
                    continue
                break
            if i < len(lines) and lines[i].strip() == "":
                i += 1
            continue
        out.append(line)
        i += 1
    return "\n".join(out)

def read(p):
    with open(p, encoding="utf-8") as f:
        return f.read()


def write(p, s):
    if DRY:
        print("[dry] would write %s (%d bytes)" % (os.path.relpath(p, ROOT), len(s)))
        return
    with open(p, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)
    print("wrote %s" % os.path.relpath(p, ROOT))


def sync_otel():
    p = os.path.join(MON, "60-otel-collector.yaml")
    s = read(p)
    # 用 config.yaml 块的起止做替换：从 "  config.yaml: |" 到下一个顶格 "---" 或下一个 2 空格键
    pat = re.compile(r"^  config\.yaml: \|\n(?:    .*\n|\n)*?(?=^---$|^  [a-zA-Z_]|^\S)", re.M)
    if not pat.search(s):
        print("SKIP otel: 没找到 config.yaml 块")
        return
    s2 = pat.sub(OTEL_BLOCK, s, count=1)
    write(p, s2)


def sync_prometheus():
    p = os.path.join(MON, "30-prometheus.yaml")
    s = read(p)
    for name in ("loki", "tempo"):
        s2 = drop_block(s, r"^\s*- job_name: %s$" % name)
        if s2 == s:
            print("SKIP prometheus: job %s 未找到（可能已删）" % name)
        s = s2
    s = s.replace("--storage.tsdb.retention.time=7d", "--storage.tsdb.retention.time=3d")
    s = s.replace("port: 8888", "port: 8889")
    write(p, s)


def sync_rules():
    p = os.path.join(MON, "31-corp-rules.yaml")
    s = read(p)
    for name in ("LokiDown", "TempoDown"):
        s2 = drop_block(s, r"^\s*- alert: %s$" % name)
        if s2 == s:
            print("SKIP rules: %s 未找到（可能已删）" % name)
        s = s2
    s = s.replace(
        "Jaeger UI 不可用时仍可从 Grafana/Tempo 查链路，所以定为 warning。",
        "Jaeger 是当前唯一的 trace 后端（Tempo 已于阶段二下线），它挂等于链路查询全断；保留 warning 以免和业务故障抢主告警位。",
    )
    write(p, s)


def sync_replicas(fname, note):
    p = os.path.join(MON, fname)
    s = read(p)
    if "replicas: 0" in s:
        print("SKIP %s: 已是 0 副本" % fname)
        return
    s2 = re.sub(r"^  replicas: \d+", "  replicas: 0  # %s" % note, s, count=1, flags=re.M)
    if s2 == s:
        print("WARN %s: 没找到 spec.replicas" % fname)
    write(p, s2)


def sync_dashboards():
    bad = os.path.join(DASH, "otel-infrastructure.json")
    if os.path.exists(bad):
        if DRY:
            print("[dry] would delete dashboards/otel-infrastructure.json")
        else:
            os.remove(bad)
            print("deleted dashboards/otel-infrastructure.json")
    p = os.path.join(DASH, "home-overview.json")
    s = read(p)
    for a, b in (
        ('"query": "loki"', '"query": "elasticsearch"'),
        ('"text": "Loki"', '"text": "Elasticsearch"'),
        ('"value": "loki-main"', '"value": "es-main"'),
        ('"type": "loki"', '"type": "elasticsearch"'),
    ):
        s = s.replace(a, b)
    json.loads(s)  # 保证仍是合法 JSON
    write(p, s)
    # 清掉服务拓扑看板里指向 tempo 的引用说明（如果有）
    p2 = os.path.join(DASH, "otel-service-map.json")
    if os.path.exists(p2):
        s2 = read(p2)
        if "tempo" in s2:
            print("NOTE: otel-service-map.json 仍引用 tempo，改为 Jaeger 手工检索（看板保留，数据源字段不生效）")


def sync_es_alerts():
    write(os.path.join(MON, "63-es-alerts.yaml"), ES_ALERTS)


if __name__ == "__main__":
    sync_otel()
    sync_prometheus()
    sync_rules()
    sync_replicas("61-loki.yaml", "阶段二下线：日志只走 ELK，Loki 保留清单便于回滚")
    sync_replicas("62-tempo.yaml", "阶段二下线：trace 只走 Jaeger，Tempo 保留清单便于回滚")
    sync_dashboards()
    sync_es_alerts()
    print("done")
