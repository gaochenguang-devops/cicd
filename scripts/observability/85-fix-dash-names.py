#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""看板补丁 3：指标改名对齐 KSM 2.14 / OTel servicegraph，并给条件型面板加 or vector(0)。

改动点（每一条都有实测依据）：
 1. kube_hpa_*                    → kube_horizontalpodautoscaler_*   （KSM 2.14 改名，实测新指标存在）
    kube_hpa_labels               → kube_horizontalpodautoscaler_info
 2. kube_statefulset_labels       → kube_statefulset_created          （2.14 无 *_labels）
    kube_daemonset_labels         → kube_daemonset_created
    kube_networkpolicy_labels     → kube_networkpolicy_created
 3. traces_service_graph_request_failed_total
                                  → traces_service_graph_request_total{failed="true"}
    （OTel servicegraph 用 failed 标签，不存在独立 _failed_total 指标；实测 8890 无此名）
 4. 以比较运算结尾的条件型表达式追加 or vector(0)，让「无异常」显示 0 而不是 No data
 5. 1860-node-exporter-full 删掉本机（虚拟机）永远不可能有数据的硬件类面板
"""
import json
import glob
import os
import re

RENAME = [
    ('kube_hpa_labels', 'kube_horizontalpodautoscaler_info'),
    ('kube_hpa_status_current_replicas', 'kube_horizontalpodautoscaler_status_current_replicas'),
    ('kube_hpa_spec_max_replicas', 'kube_horizontalpodautoscaler_spec_max_replicas'),
    ('kube_hpa_spec_min_replicas', 'kube_horizontalpodautoscaler_spec_min_replicas'),
    ('kube_statefulset_labels', 'kube_statefulset_created'),
    ('kube_daemonset_labels', 'kube_daemonset_created'),
    ('kube_networkpolicy_labels', 'kube_networkpolicy_created'),
    ('traces_service_graph_request_failed_total', 'traces_service_graph_request_total{failed="true"}'),
]

# 本机为虚拟机 / 内核未启用 PSI：这些采集源物理上不存在，面板永久为 No data
DROP_TITLES_1860 = {
    'Pressure', 'Hardware Temperature Monitor', 'Hardware Fan Speed',
    'ECC Memory Errors', 'Power Supply Status', 'CPU Throttling',
    'CPU Frequency Scaling',
}

counts = {}


def bump(k):
    counts[k] = counts.get(k, 0) + 1


def fix_expr(e):
    for a, b in RENAME:
        if a in e:
            e = e.replace(a, b)
            bump('rename:' + a)
    # 条件型：以比较运算结尾、且尚未有 or vector(0)
    if 'vector(' not in e and re.search(r'(==\s*1|>\s*1|>\s*0|<\s*1)\s*$', e.strip()):
        e = e.rstrip() + ' or vector(0)'
        bump('vector0')
    return e


def walk_fix(ps, fname):
    for p in ps:
        if p.get('type') == 'row' and p.get('panels'):
            walk_fix(p['panels'], fname)
        for t in (p.get('targets') or []):
            if t.get('expr'):
                t['expr'] = fix_expr(t['expr'])
        # 面板级数据源兜底
        ds = p.get('datasource')
        if isinstance(ds, dict) and ds.get('uid') == 'prom-main':
            ds['uid'] = 'thanos-main'
            bump('panel_ds')


def prune(ps, drop_titles):
    out = []
    for p in ps:
        if p.get('type') == 'row' and p.get('panels') is not None:
            p['panels'] = prune(p['panels'], drop_titles)
            if not p['panels']:
                bump('drop_empty_row')
                continue
        elif p.get('title') in drop_titles and p.get('type') not in ('row',):
            bump('drop:' + p['title'])
            continue
        out.append(p)
    return out


for path in sorted(glob.glob('manifests/monitoring/dashboards/*.json')):
    name = os.path.basename(path)
    d = json.load(open(path, encoding='utf-8'))
    walk_fix(d.get('panels', []), name)
    if name.startswith('1860-'):
        before = len(str(d))
        d['panels'] = prune(d['panels'], DROP_TITLES_1860)
        print(f'  1860 体积 {before} -> {len(str(d))}')
    json.dump(d, open(path, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'  ok {name}')

print('\n统计:')
for k, v in sorted(counts.items(), key=lambda x: -x[1]):
    print(f'  {k:52} {v}')