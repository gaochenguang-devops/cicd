#!/usr/bin/env bash
set -uo pipefail
D=/root/mon-verify; mkdir -p $D
kubectl -n monitoring get cm prometheus-config -o jsonpath='{.data.prometheus\.yaml}' > $D/prometheus.yaml
kubectl -n monitoring get cm prometheus-rules  -o jsonpath='{.data.corp-rules\.yml}'   > $D/rules.yml
kubectl -n monitoring get cm alertmanager-config -o jsonpath='{.data.alertmanager\.yml}' > $D/am.yml
echo "文件: $(wc -l < $D/prometheus.yaml) 行 prometheus / $(wc -l < $D/rules.yml) 行 rules / $(wc -l < $D/am.yml) 行 am"
echo
echo "=== prometheus.yaml 里 blackbox 目标 ==="
grep -n "podinfo\|webapp\|blackbox-http\|targets" -A2 $D/prometheus.yaml | sed -n '1,60p'
echo
echo "=== prometheus.yaml 里 rule_files ==="
grep -n "rule_files" -A6 $D/prometheus.yaml
echo
echo "=== alertmanager.yml 全文 ==="
cat $D/am.yml