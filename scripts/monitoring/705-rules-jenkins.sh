#!/usr/bin/env bash
set -uo pipefail
D=/root/mon-verify
echo "=== prometheus-config keys ==="
kubectl -n monitoring get cm prometheus-config -o json | python3 -c 'import sys,json;print(list(json.load(sys.stdin)["data"].keys()))'
echo
echo "=== blackbox 抓取段 ==="
kubectl -n monitoring get cm prometheus-config -o json | python3 -c '
import sys,json,re
d=json.load(sys.stdin)["data"]
for k,v in d.items():
    if "scrape_configs" in v:
        i=v.find("job_name: blackbox")
        print("--- key:",k)
        print(v[i-200:i+1400] if i>0 else "no blackbox job")
'
echo
echo "=== 规则：jenkins 组 ==="
sed -n "$(grep -n 'corp-jenkins-build' $D/rules.yml | head -1 | cut -d: -f1),+60p" $D/rules.yml
echo
echo "=== 规则：PodDensityHigh ==="
grep -n "PodDensityHigh" -A12 $D/rules.yml