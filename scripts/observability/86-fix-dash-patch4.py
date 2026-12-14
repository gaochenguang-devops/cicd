#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""看板补丁 4：修 failed 标签语法、删物理不存在的采集源、给 5xx/条件型补 vector(0)。

依据（均在服务器实测）：
  - node_pressure_*            不存在：内核未启 PSI（/proc/pressure 不存在）
  - node_cooling_device_*      存在但 max_state=0（虚拟机假设备），除法恒为 NaN
  - node_systemd_socket_*      0 条：本机没有 socket 类 unit
  - node_kernel_hung_tasks_total 0 条
  - node_cpu_core_throttles_total 0 条（VM 无 RAPL/限频）
  - _failed_total{...}{...}    上一步改名后多出一个大括号，属语法错误（HTTP 400）
"""
import glob
import json
import os
import re

DROP_KEYWORDS = [
    'node_pressure_', 'node_cooling_device', 'node_systemd_socket_',
    'node_kernel_hung_tasks_total', 'node_cpu_core_throttles_total',
]


def fix_expr(e):
    # {failed="true"}{client=...} -> {failed="true",client=...}
    e = e.replace('traces_service_graph_request_total{failed="true"}{',
                  'traces_service_graph_request_total{failed="true",')
    return e


def add_vector0(e):
    if 'vector(' in e:
        return e
    return e.rstrip() + ' or vector(0)'


stats = {}


def bump(k):
    stats[k] = stats.get(k, 0) + 1


for path in sorted(glob.glob('manifests/monitoring/dashboards/*.json')):
    name = os.path.basename(path)
    d = json.load(open(path, encoding='utf-8'))

    def process(ps, parent_rows):
        out = []
        for p in ps:
            if p.get('type') == 'row' and p.get('panels') is not None:
                p['panels'] = process(p['panels'], out)
                if not p['panels']:
                    bump('drop_row_empty')
                    continue
            targets = p.get('targets') or []
            kept = []
            for t in targets:
                e = t.get('expr')
                if not e:
                    kept.append(t)
                    continue
                if any(k in e for k in DROP_KEYWORDS):
                    bump('drop_expr:' + next(k for k in DROP_KEYWORDS if k in e))
                    continue
                e = fix_expr(e)
                if '5xx' in (p.get('title') or ''):
                    e = add_vector0(e)
                    bump('vector0_5xx')
                t['expr'] = e
                kept.append(t)
            if targets and not kept:
                bump('drop_panel:' + str(p.get('title'))[:40])
                continue
            if kept:
                p['targets'] = kept
            out.append(p)
        return out

    d['panels'] = process(d.get('panels', []), [])

    # PVC 未绑定 / HPA current==max 这类条件型补 0
    def walk(ps):
        for p in ps:
            if p.get('panels'):
                walk(p['panels'])
            for t in (p.get('targets') or []):
                e = t.get('expr') or ''
                if re.search(r'(phase!="Bound"\}==1|_current_replicas\{[^}]*\}\s*==\s*kube_horizontalpodautoscaler_spec_max_replicas)', e):
                    t['expr'] = add_vector0(e)
                    bump('vector0_cond')
    walk(d.get('panels', []))

    json.dump(d, open(path, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print('ok', name)

print('\n统计:')
for k, v in sorted(stats.items(), key=lambda x: -x[1]):
    print(f'  {k:45} {v}')