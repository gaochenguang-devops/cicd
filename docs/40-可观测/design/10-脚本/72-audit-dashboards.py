#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""体检 12 张看板：数据源 uid、模板变量、panel 数与 expr 数。"""
import glob
import json
import os
import re

for p in sorted(glob.glob('manifests/monitoring/dashboards/*.json')):
    d = json.load(open(p, encoding='utf-8'))
    s = json.dumps(d, ensure_ascii=False)
    uids = sorted(set(re.findall(r'"uid":\s*"([^"]+)"', s)))
    print('=' * 70)
    print(os.path.basename(p), '| uids:', uids)
    for v in d.get('templating', {}).get('list', []):
        ds = v.get('datasource')
        ds = ds.get('uid') if isinstance(ds, dict) else ds
        q = v.get('query')
        q = q if isinstance(q, str) else json.dumps(q, ensure_ascii=False)
        print(f"    var {v.get('name')}: type={v.get('type')} ds={ds} current={v.get('current')} query={str(q)[:80]}")
    n_panel = 0
    n_expr = 0
    bad_ds = []

    def walk(ps):
        global n_panel, n_expr
        for x in ps:
            if x.get('type') == 'row' and x.get('panels'):
                walk(x['panels'])
            if x.get('type') not in ('row', 'text', 'dashlist'):
                n_panel += 1
                dss = x.get('datasource') or {}
                if isinstance(dss, dict) and dss.get('uid') not in (None, '${ds}', '${logs_ds}'):
                    bad_ds.append((x.get('title'), dss.get('uid')))
                for t in (x.get('targets') or []):
                    if t.get('expr'):
                        n_expr += 1
            if x.get('panels'):
                walk(x['panels'])

    walk(d.get('panels', []))
    print(f'    panels={n_panel} exprs={n_expr} hardcoded_ds={bad_ds[:5]}')