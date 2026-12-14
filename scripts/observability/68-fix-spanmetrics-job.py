#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""修掉 67 号脚本插歪的 otel-spanmetrics job（缩进错位），按真实 2 空格缩进重新插入。"""
import json
import subprocess
import time

NS = 'monitoring'
import glob

BK = sorted(glob.glob('/root/spanmetrics-backup-*'))[-1]


def sh(cmd, check=True):
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if check and p.returncode != 0:
        raise SystemExit(f'FAILED: {cmd}\n{p.stderr[:600]}')
    return p.stdout


orig = open(f'{BK}/prometheus.yml', encoding='utf-8').read()
print('备份文件:', f'{BK}/prometheus.yml', '行数', len(orig.split('\n')))

lines = orig.split('\n')
if any('otel-spanmetrics' in ln for ln in lines):
    raise SystemExit('备份里已经带了 job，说明备份取错了')

anchor = next(i for i, ln in enumerate(lines) if ln.strip() == '- job_name: otel-collector')
end = next((j for j in range(anchor + 1, len(lines)) if lines[j].lstrip().startswith('- job_name:')), len(lines))
print('otel-collector job 行:', anchor + 1, '下一个 job 行:', end + 1)

job = [
    '  # OTel spanmetrics 派生指标（span -> RED），只在本机 8890 暴露，由 Prometheus 抓取',
    '  - job_name: otel-spanmetrics',
    '    scrape_interval: 30s',
    '    honor_labels: true',
    '    static_configs:',
    "      - targets: ['192.168.200.12:8890']",
    '        labels:',
    '          cluster: corp-single-node',
]
lines[end:end] = job
text = '\n'.join(lines)

rv = json.loads(sh(f'kubectl -n {NS} get cm prometheus-config -o json'))['metadata']['resourceVersion']
cm = {'apiVersion': 'v1', 'kind': 'ConfigMap',
      'metadata': {'name': 'prometheus-config', 'namespace': NS, 'resourceVersion': rv},
      'data': {'prometheus.yml': text}}
open('/tmp/prom-cm.json', 'w', encoding='utf-8').write(json.dumps(cm, ensure_ascii=False))
sh('kubectl replace -f /tmp/prom-cm.json')
print('CM 已替换')

# 等 kubelet 把新内容同步进容器（CM 卷热更新通常 30~90s）
for i in range(20):
    time.sleep(6)
    g = sh("kubectl -n monitoring exec deploy/prometheus -c prometheus -- "
           "sh -c 'grep -c otel-spanmetrics /etc/prometheus/prometheus.yml'", check=False).strip()
    if g.isdigit() and int(g) > 0:
        print(f'容器内配置已更新（第 {(i+1)*6}s）')
        break
else:
    print('容器内配置仍未更新，准备 rollout restart')
    sh('kubectl -n monitoring rollout restart deploy/prometheus')

chk = sh("kubectl -n monitoring exec deploy/prometheus -c prometheus -- "
         "promtool check config /etc/prometheus/prometheus.yml 2>&1 | tail -3", check=False)
print(chk)
sh('kubectl -n monitoring exec deploy/prometheus -c prometheus -- wget -qO- --post-data="" '
   'http://localhost:9090/-/reload', check=False)
time.sleep(10)

out = sh("kubectl -n monitoring exec deploy/prometheus -c prometheus -- "
         "wget -qO- http://localhost:9090/api/v1/targets | python3 -c \""
         "import sys,json;d=json.load(sys.stdin)['data']['activeTargets'];"
         "print('targets',len(d));"
         "[print(t['labels'].get('job'),t['health'],t['scrapeUrl']) for t in d if 'spanmetrics' in t['labels'].get('job','')]\"", check=False)
print(out)