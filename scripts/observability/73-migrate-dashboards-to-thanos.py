#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把看板里所有 prom-main 数据源引用迁到 thanos-main（阶段二删了 prom-main 导致大片空白）。

处理四类引用：
1) panel.targets[].datasource.uid / panel.datasource.uid == 'prom-main'
2) 模板变量 datasource 字段（字符串或 {type,uid}）
3) 模板变量 query（label_values 的查询源）/ current.value
4) type=datasource 的变量：current 直接钉成 thanos-main；current 为空的也补上
"""
import glob
import json
import os

OLD, NEW = 'prom-main', 'thanos-main'
NEW_TEXT = 'Thanos'
changed = []


def fix_ds_obj(o):
    """datasource 可能是字符串或 {type,uid}"""
    if isinstance(o, str):
        return NEW if o == OLD else o
    if isinstance(o, dict):
        if o.get('uid') == OLD:
            o['uid'] = NEW
        if o.get('type') == 'prometheus' and not o.get('uid'):
            o['uid'] = NEW
    return o


def walk_panels(ps, stats):
    for p in ps:
        if p.get('type') == 'row' and p.get('panels'):
            walk_panels(p['panels'], stats)
        if 'datasource' in p:
            before = json.dumps(p['datasource'])
            p['datasource'] = fix_ds_obj(p['datasource'])
            if json.dumps(p['datasource']) != before:
                stats['panel_ds'] += 1
        for t in (p.get('targets') or []):
            if 'datasource' in t:
                before = json.dumps(t['datasource'])
                t['datasource'] = fix_ds_obj(t['datasource'])
                if json.dumps(t['datasource']) != before:
                    stats['target_ds'] += 1
        if p.get('panels'):
            walk_panels(p['panels'], stats)


for path in sorted(glob.glob('manifests/monitoring/dashboards/*.json')):
    d = json.load(open(path, encoding='utf-8'))
    stats = {'panel_ds': 0, 'target_ds': 0, 'var': 0, 'var_current': 0}

    walk_panels(d.get('panels', []), stats)

    for v in d.get('templating', {}).get('list', []):
        # 数据源字段
        if 'datasource' in v:
            before = json.dumps(v['datasource'])
            v['datasource'] = fix_ds_obj(v['datasource'])
            if json.dumps(v['datasource']) != before:
                stats['var'] += 1
        # constant 变量的 query 就是数据源名
        if v.get('type') == 'constant' and v.get('query') == OLD:
            v['query'] = NEW
            v['current'] = {'selected': True, 'text': NEW_TEXT, 'value': NEW}
            stats['var_current'] += 1
        # datasource 类型变量：钉死 current，否则删掉的数据源会留下空值
        if v.get('type') == 'datasource':
            v['current'] = {'selected': True, 'text': NEW_TEXT, 'value': NEW}
            stats['var_current'] += 1
        # 其它变量的 current 若指向旧源
        cur = v.get('current')
        if isinstance(cur, dict) and cur.get('value') == OLD:
            cur['value'] = NEW
            cur['text'] = NEW_TEXT
            stats['var_current'] += 1

    raw = json.dumps(d, ensure_ascii=False, indent=2)
    if OLD in raw:
        print('!! 仍有 prom-main:', path)
    open(path, 'w', encoding='utf-8').write(raw)
    total = sum(stats.values())
    if total:
        changed.append((os.path.basename(path), stats))
        print(os.path.basename(path), stats)

print('\n共修改', len(changed), '个看板')