#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把仓库里的 monitoring 清单校验后应用到集群，并逐字比对 CM 内容是否与线上一致。"""
import json
import subprocess
import sys

import yaml

FILES = ['/root/manifests/monitoring/30-prometheus.yaml',
         '/root/manifests/monitoring/60-otel-collector.yaml']


def sh(cmd):
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    return p.returncode, p.stdout, p.stderr


for f in FILES:
    rc, out, err = sh(f'kubectl apply -f {f}')
    print(f'--- {f}\n{out.strip()}{err.strip()}')

# 语义比对：仓库 CM data vs 线上 CM data
pairs = [('/root/manifests/monitoring/30-prometheus.yaml', 'prometheus-config', 'prometheus.yml'),
         ('/root/manifests/monitoring/60-otel-collector.yaml', 'otel-collector-config', 'config.yaml')]

for path, cmname, key in pairs:
    docs = [d for d in yaml.safe_load_all(open(path, encoding='utf-8')) if d]
    want = [d for d in docs if d.get('kind') == 'ConfigMap' and d['metadata']['name'] == cmname][0]['data'][key]
    rc, out, err = sh(f'kubectl -n monitoring get cm {cmname} -o json')
    have = json.loads(out)['data'][key]
    same = want.strip() == have.strip()
    print(f'[compare] {cmname}/{key}: {"IDENTICAL" if same else "DIFF"}  (repo {len(want)}B / cluster {len(have)}B)')
    if not same:
        wl, hl = want.strip().split('\n'), have.strip().split('\n')
        for i in range(max(len(wl), len(hl))):
            a = wl[i] if i < len(wl) else '<missing>'
            b = hl[i] if i < len(hl) else '<missing>'
            if a != b:
                print(f'   first diff line {i+1}:\n     repo: {a}\n     live: {b}')
                break