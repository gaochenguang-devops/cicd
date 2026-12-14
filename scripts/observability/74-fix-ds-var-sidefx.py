#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""修正 73 号的副作用：datasource 变量不能一律钉成 Thanos。

- query == 'elasticsearch' 的变量（如 logs_ds）恢复成 es-main / Elasticsearch
- constant 变量 options 里残留的 prom-main 清掉（只是缓存，但会让 UI 下拉显示旧值）
"""
import glob
import json

fixed = []
for path in sorted(glob.glob('manifests/monitoring/dashboards/*.json')):
    d = json.load(open(path, encoding='utf-8'))
    touched = False
    for v in d.get('templating', {}).get('list', []):
        if v.get('type') == 'datasource':
            plugin = v.get('query')
            if plugin == 'elasticsearch':
                v['current'] = {'selected': True, 'text': 'Elasticsearch', 'value': 'es-main'}
                touched = True
            elif plugin == 'prometheus':
                v['current'] = {'selected': True, 'text': 'Thanos', 'value': 'thanos-main'}
        if v.get('type') == 'constant':
            opts = v.get('options') or []
            keep = [o for o in opts if o.get('value') != 'prom-main']
            if len(keep) != len(opts):
                if keep:
                    v['options'] = keep
                else:
                    v['options'] = [{'selected': True, 'text': 'Thanos', 'value': 'thanos-main'}]
                touched = True
    if touched:
        open(path, 'w', encoding='utf-8').write(json.dumps(d, ensure_ascii=False, indent=2))
        fixed.append(path.split('/')[-1].split('\\')[-1])

print('修正:', fixed)
for path in sorted(glob.glob('manifests/monitoring/dashboards/*.json')):
    raw = open(path, encoding='utf-8').read()
    if 'prom-main' in raw:
        print('STILL:', path)