#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 12 张看板抽出所有 expr，变量替换为通配值（等值匹配也要改成正则，否则 instance=".*" 永远匹配不到）。"""
import glob
import json
import os
import re

SUBS = [
    ('$__rate_interval', '5m'), ('$__interval', '1m'), ('${__rate_interval}', '5m'),
    ('$resolution', '30s'), ('$__range', '1h'),
    ('$cluster', '.*'), ('$namespace', '.*'), ('$node', '.*'),
    ('$job', '.*'), ('$instance', '.*'), ('$workload', '.*'), ('$container', '.*'),
    ('$pod', '.*'), ('$service', '.*'), ('$__all', '.*'), ('$jvm_job', '.*'),
    ('$destination_workload', '.*'), ('$datasource', 'thanos-main'),
]


def norm(e):
    for a, b in SUBS:
        e = e.replace(a, b)
    # 变量替换后如果是等值匹配，改成正则匹配（真值形如 192.168.200.12:9100）
    e = re.sub(r'=("\.\*")', r'=~\1', e)
    return e


items = []
for path in sorted(glob.glob('manifests/monitoring/dashboards/*.json')):
    d = json.load(open(path, encoding='utf-8'))
    name = os.path.basename(path).replace('.json', '')
    panels = []

    def walk(ps):
        for p in ps:
            if p.get('type') == 'row' and p.get('panels'):
                walk(p['panels'])
            panels.append(p)
            if p.get('panels'):
                walk(p['panels'])

    walk(d.get('panels', []))
    for p in panels:
        for t in (p.get('targets') or []):
            e = t.get('expr')
            if not e or t.get('hide'):
                continue
            items.append({'dash': name, 'panel': p.get('title'), 'type': p.get('type'),
                          'expr': norm(e), 'raw': e[:200]})

json.dump(items, open('scripts/observability/exprs.json', 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
print('exprs:', len(items))