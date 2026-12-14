#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""为 OTel Collector 打开 spanmetrics connector（链路 → RED 指标），并在 Prometheus 增加抓取 job。

为什么加：Tempo 下线后 traces_spanmetrics_* 消失，app-red / otel-service-map / 首页共 4 个面板变空。
spanmetrics 是 OTel 官方的「从 span 派生指标」方案：collector 仍然只接收 trace，
派生的指标只在本机 8890 暴露，由 Prometheus 正常抓取，不引入新的指标后端。

幂等：已存在的段落会跳过。
"""
import json
import os
import subprocess
import time

NS = 'monitoring'
TS = time.strftime('%H%M%S')
BK = f'/root/spanmetrics-backup-{TS}'
os.makedirs(BK, exist_ok=True)


def sh(cmd, check=True):
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if check and p.returncode != 0:
        raise SystemExit(f'FAILED: {cmd}\n{p.stderr[:800]}')
    return p.stdout


def get_cm(name, key):
    raw = sh(f'kubectl -n {NS} get cm {name} -o json')
    return json.loads(raw)['data'][key]


def put_cm(name, key, text, path):
    with open(path, 'w', encoding='utf-8') as f:
        f.write(text)
    rv = json.loads(sh(f'kubectl -n {NS} get cm {name} -o json'))['metadata']['resourceVersion']
    cm = {
        'apiVersion': 'v1', 'kind': 'ConfigMap',
        'metadata': {'name': name, 'namespace': NS, 'resourceVersion': rv},
        'data': {key: text},
    }
    with open(path + '.json', 'w', encoding='utf-8') as f:
        json.dump(cm, f, ensure_ascii=False)
    sh(f'kubectl replace -f {path}.json')


# ---------- 1. OTel Collector ----------
cfg = get_cm('otel-collector-config', 'config.yaml')
open(f'{BK}/otel-collector-config.yaml', 'w', encoding='utf-8').write(cfg)

if 'connectors:' not in cfg:
    block = """connectors:
  # spanmetrics：把 trace 就地聚合成 calls_total / latency_bucket 指标
  # 目的：链路仍在 Jaeger，但服务级 RED（速率/错误/延迟）能被 Prometheus 抓走
  spanmetrics:
    namespace: traces
    metrics_flush_interval: 15s
    histogram:
      explicit:
        buckets: [5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s, 10s]
    dimensions:
      - name: http.method
        default: GET
      - name: http.status_code
      - name: rpc.grpc.status_code

"""
    cfg = cfg.replace('exporters:', block + 'exporters:', 1)

if 'prometheus:' not in cfg.split('service:')[0]:
    exporter = """
  # 只给 spanmetrics 用：本机 8890 暴露，Prometheus 的 otel-spanmetrics job 抓它
  prometheus:
    endpoint: 0.0.0.0:8890
    resource_to_telemetry_conversion:
      enabled: true

"""
    cfg = cfg.replace('\nservice:', exporter + 'service:', 1)

if 'spanmetrics]' not in cfg and 'metrics/spanmetrics' not in cfg:
    cfg = cfg.replace('exporters: [otlp/jaeger]', 'exporters: [otlp/jaeger, spanmetrics]', 1)
    pipeline = """    # trace 派生指标：spanmetrics 作为 receiver、prometheus 作为 exporter
    metrics/spanmetrics:
      receivers: [spanmetrics]
      exporters: [prometheus]
"""
    cfg = cfg.rstrip('\n') + '\n' + pipeline

put_cm('otel-collector-config', 'config.yaml', cfg, f'{BK}/otel-new.yaml')
print('[1] otel-collector-config 已更新')

sh(f'kubectl -n {NS} rollout restart ds/otel-collector')
sh(f'kubectl -n {NS} rollout status ds/otel-collector --timeout=180s', check=False)

# ---------- 2. Prometheus 抓取 job ----------
prom = get_cm('prometheus-config', 'prometheus.yml')
open(f'{BK}/prometheus.yml', 'w', encoding='utf-8').write(prom)

if 'otel-spanmetrics' not in prom:
    lines = prom.split('\n')
    anchor = None
    for i, ln in enumerate(lines):
        if ln.strip() == '- job_name: otel-collector':
            anchor = i
            break
    if anchor is None:
        raise SystemExit('找不到 otel-collector job 锚点')
    # 找该 job 的结束位置（下一个 job_name 行）
    end = len(lines)
    for j in range(anchor + 1, len(lines)):
        if '- job_name:' in lines[j]:
            end = j
            break
    job = """      # OTel spanmetrics 派生指标（span → RED），只在本机 8890
      - job_name: otel-spanmetrics
        scrape_interval: 30s
        honor_labels: true
        static_configs:
          - targets: ['192.168.200.12:8890']
            labels:
              cluster: corp-single-node
""".rstrip('\n').split('\n')
    lines[end:end] = job
    prom = '\n'.join(lines)
    put_cm('prometheus-config', 'prometheus.yml', prom, f'{BK}/prom-new.yaml')
    print('[2] prometheus-config 已加 otel-spanmetrics job')
else:
    print('[2] prometheus-config 已存在 otel-spanmetrics job，跳过')

sh('kubectl -n monitoring exec deploy/prometheus -c prometheus -- '
   'wget -qO- --post-data="" http://localhost:9090/-/reload', check=False)
time.sleep(6)
print('[3] prometheus reload 已触发')

# ---------- 3. 校验 ----------
out = sh("kubectl -n monitoring get pod -l app=otel-collector -o jsonpath='{.items[0].status.phase}'", check=False)
print('[4] otel-collector pod:', out.strip())
m = sh("kubectl -n monitoring exec deploy/prometheus -c prometheus -- "
       "wget -qO- http://192.168.200.12:8890/metrics 2>/dev/null | grep -c 'traces_spanmetrics'", check=False)
print('[5] 8890 上 traces_spanmetrics 行数:', m.strip())
q = sh("kubectl -n monitoring exec deploy/prometheus -c prometheus -- "
       "wget -qO- 'http://localhost:9090/api/v1/label/__name__/values' | tr ',' '\\n' | grep spanmetrics | head -5", check=False)
print('[6] Prometheus 里 spanmetrics 指标名:\n' + q.strip()[:600])