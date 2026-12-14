#!/usr/bin/env bash
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
echo "=== 经网关取 job 状态 ==="
curl -sk -u "breakglass:$PW" --resolve jenkins.corp.local:443:192.168.200.210 \
  "https://jenkins.corp.local/job/maven-demo-pipeline/api/json?tree=builds%5Bnumber,building,result,timestamp%5D" | head -c 600
echo
echo "=== 当前 agent Pod ==="
kubectl -n jenkins get pods -l jenkins=slave --no-headers 2>/dev/null | head -5
kubectl -n jenkins get pods --no-headers | grep -i "maven" | head -5