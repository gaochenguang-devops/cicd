#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""在集群内逐个 expr 打 Thanos，输出「空 / 有数据 / 报错」三分类，并按看板汇总。"""
import json
import urllib.parse
import urllib.request
from collections import defaultdict

API = 'http://thanos-query.monitoring.svc.cluster.local:10902/api/v1/query'
items = json.load(open('/tmp/exprs.json', encoding='utf-8'))

stat = defaultdict(lambda: {'ok': 0, 'empty': 0, 'err': 0})
empties = []

for it in items:
    url = API + '?' + urllib.parse.urlencode({'query': it['expr']})
    try:
        d = json.load(urllib.request.urlopen(url, timeout=25))
    except Exception as ex:  # noqa: BLE001
        stat[it['dash']]['err'] += 1
        empties.append((it['dash'], it['panel'], 'ERR', it['expr'][:90].replace('\n', ' ') + ' | ' + str(ex)[:40]))
        continue
    if d.get('status') != 'success':
        stat[it['dash']]['err'] += 1
        empties.append((it['dash'], it['panel'], 'ERR', it['expr'][:80].replace('\n', ' ') + ' | ' + str(d.get('error'))[:50]))
        continue
    n = len(d['data']['result'])
    if n == 0:
        stat[it['dash']]['empty'] += 1
        empties.append((it['dash'], it['panel'], 'EMPTY', it['expr'][:90].replace('\n', ' ')))
    else:
        stat[it['dash']]['ok'] += 1

print('看板'.ljust(36), 'ok / empty / err')
for dash, s in stat.items():
    print(f"{dash[:34]:<36} {s['ok']:>4} / {s['empty']:>4} / {s['err']:>3}")

print('\n=== 空或报错的明细 ===')
cur = None
for dash, panel, kind, e in empties:
    if dash != cur:
        print('\n##', dash)
        cur = dash
    print(f'   [{kind}] {panel} :: {e}')