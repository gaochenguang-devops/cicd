#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""逐个面板验证：把每个 expr 的变量替换成通配值，直接打 Thanos 的 instant query，看有没有序列。

用法（在服务器上，先 kubectl port-forward svc/thanos-query 19090:10902）:
  python3 75-verify-panels.py /root/dash-audit
"""
import glob
import json
import os
import sys
import urllib.parse
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else '/root/dash-audit'
API = 'http://127.0.0.1:19090/api/v1/query'

SUBS = [
    ('$__rate_interval', '5m'), ('$__interval', '1m'), ('${__rate_interval}', '5m'),
    ('$resolution', '30s'), ('$cluster', '.*'), ('$namespace', '.*'), ('$node', '.*'),
    ('$job', '.*'), ('$instance', '.*'), ('$workload', '.*'), ('$container', '.*'),
    ('$pod', '.*'), ('$service', '.*'), ('$__all', '.*'),
]


def norm(e):
    for a, b in SUBS:
        e = e.replace(a, b)
    return e


def q(expr):
    url = API + '?' + urllib.parse.urlencode({'query': expr})
    try:
        d = json.load(urllib.request.urlopen(url, timeout=20))
    except Exception as ex:  # noqa: BLE001
        return -1, 'ERR ' + str(ex)[:60]
    if d.get('status') != 'success':
        return -1, str(d.get('error'))[:80]
    return len(d['data']['result']), ''


total = empty = err = 0
rows = []
for path in sorted(glob.glob(os.path.join(BASE, '*.json'))):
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
            n, note = q(norm(e))
            total += 1
            if n == 0:
                empty += 1
                rows.append((name, p.get('title'), 'EMPTY', e[:110]))
            elif n < 0:
                err += 1
                rows.append((name, p.get('title'), 'ERR', e[:80] + ' | ' + note))

print(f'总查询 {total} 条：有数据 {total-empty-err}，空 {empty}，报错 {err}\n')
cur = None
for name, title, kind, e in rows:
    if name != cur:
        print('##', name)
        cur = name
    print(f'   [{kind}] {title} :: {e}')