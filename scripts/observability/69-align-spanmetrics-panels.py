#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 4 个 spanmetrics 面板对齐 OTel Collector 0.160 的真实指标名。

实测（curl 192.168.200.12:8890/metrics，配置 namespace: traces）：
  traces_calls_total
  traces_duration_milliseconds_bucket / _sum / _count
标签：service_name / span_name / span_kind / status_code(STATUS_CODE_OK|ERROR) / http_method
旧面板写的是 Tempo 时代的名字 traces_spanmetrics_calls_total / traces_spanmetrics_latency_bucket，已经不存在。
"""
import json
import re

FILES = {
    'home-overview.json': [
        ('sum by (service) (rate(traces_spanmetrics_calls_total[$__rate_interval]))',
         'sum by (service_name) (rate(traces_calls_total[$__rate_interval]))'),
        ('{{service}}', '{{service_name}}'),
        ('Tempo 生成的 spanmetrics。注意这条指标没有 namespace 维度，所以不受 $namespace 筛选影响，是全量视角。',
         'OTel Collector 的 spanmetrics connector 从 trace 派生（namespace 前缀 traces_）。没有 namespace 维度，不受 $namespace 筛选影响，是全量视角。'),
    ],
    'app-red.json': [
        ('sum by (service) (rate(traces_spanmetrics_calls_total[5m]))',
         'sum by (service_name) (rate(traces_calls_total[5m]))'),
        ('sum by (service, span_name) (rate(traces_spanmetrics_calls_total{status_code=~"STATUS_CODE_ERROR|2"}[5m]))',
         'sum by (service_name, span_name) (rate(traces_calls_total{status_code=~"STATUS_CODE_ERROR|2"}[5m]))'),
        ('histogram_quantile(0.95, sum by (le, service) (rate(traces_spanmetrics_latency_bucket[5m])))',
         'histogram_quantile(0.95, sum by (le, service_name) (rate(traces_duration_milliseconds_bucket[5m])))'),
        ('{{service}}', '{{service_name}}'),
    ],
    'otel-service-map.json': [
        ('sum by (service) (rate(traces_spanmetrics_calls_total[$__rate_interval]))',
         'sum by (service_name) (rate(traces_calls_total[$__rate_interval]))'),
        ('{{service}}', '{{service_name}}'),
    ],
}

BASE = 'manifests/monitoring/dashboards/'
for fn, pairs in FILES.items():
    p = BASE + fn
    raw = open(p, encoding='utf-8').read()
    d = json.loads(raw)
    for old, new in pairs:
        raw = raw.replace(old, new)
    json.loads(raw)  # 语法自检
    open(p, 'w', encoding='utf-8').write(raw)
    left = len(re.findall(r'traces_spanmetrics', raw))
    print(f'{fn}: spanmetrics 残留 {left}')
    # 顺手把 unit 说明保持一致（毫秒直方图，quantile 单位是 ms）
    if fn == 'app-red.json':
        d = json.loads(raw)
        print('   app-red panels:', len(d.get('panels', [])))