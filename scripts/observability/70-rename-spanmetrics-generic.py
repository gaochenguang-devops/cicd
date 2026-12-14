#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""通用替换：把 Tempo 时代的 spanmetrics 指标名/标签，批量改成 OTel 0.160 的真实名字。

traces_spanmetrics_calls_total        -> traces_calls_total
traces_spanmetrics_latency_bucket     -> traces_duration_milliseconds_bucket
by (service ...                       -> by (service_name ...
{{service}}                           -> {{service_name}}
"""
import glob
import json
import re

SUBS = [
    (r'traces_spanmetrics_calls_total', 'traces_calls_total'),
    (r'traces_spanmetrics_latency_bucket', 'traces_duration_milliseconds_bucket'),
    (r'traces_spanmetrics_latency_sum', 'traces_duration_milliseconds_sum'),
    (r'traces_spanmetrics_latency_count', 'traces_duration_milliseconds_count'),
    (r'by \(service\)', 'by (service_name)'),
    (r'by \(service,', 'by (service_name,'),
    (r'by \(le, service\)', 'by (le, service_name)'),
    (r'\{\{service\}\}', '{{service_name}}'),
]

for p in sorted(glob.glob('manifests/monitoring/dashboards/*.json')):
    raw = open(p, encoding='utf-8').read()
    before = raw
    for a, b in SUBS:
        raw = re.sub(a, b, raw)
    if raw == before:
        continue
    json.loads(raw)
    open(p, 'w', encoding='utf-8').write(raw)
    print('patched', p.split('/')[-1], 'left=', len(re.findall('spanmetrics', raw)))

for p in sorted(glob.glob('manifests/monitoring/dashboards/*.json')):
    r = open(p, encoding='utf-8').read()
    if 'spanmetrics_calls' in r or 'spanmetrics_latency' in r:
        print('STILL BAD:', p)