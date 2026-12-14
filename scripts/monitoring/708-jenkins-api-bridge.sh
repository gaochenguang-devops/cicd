#!/usr/bin/env bash
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
echo "  pw长度=${#PW}"
echo "=== 简单 GET ==="
curl -sk -u "breakglass:$PW" --resolve jenkins.corp.local:443:192.168.200.210 \
  "https://jenkins.corp.local/api/json?tree=jobs%5Bname%5D" -w "\n  http=%{http_code}\n" | head -c 600
echo
echo "=== 构建历史 ==="
curl -sk -u "breakglass:$PW" --resolve jenkins.corp.local:443:192.168.200.210 \
  "https://jenkins.corp.local/job/maven-demo-pipeline/api/json?tree=builds%5Bnumber,result%5D%26range=0,5" -w "\n  http=%{http_code}\n" | head -c 600
echo
echo "=== bridge 自测（Pod 内）==="
kubectl -n monitoring exec deploy/dingtalk-bridge -- sh -c 'command -v curl >/dev/null && echo have-curl || echo no-curl'
kubectl -n monitoring exec deploy/dingtalk-bridge -- sh -c 'curl -s -m 10 -o /dev/null -w "  local bridge=%{http_code}\n" -X POST -H "Content-Type: application/json" -d "{\"version\":\"4\",\"status\":\"firing\",\"alerts\":[{\"status\":\"firing\",\"labels\":{\"alertname\":\"OPS-TEST\",\"severity\":\"info\"},\"annotations\":{\"summary\":\"链路自检\"},\"startsAt\":\"2026-12-12T12:40:00Z\"}]}" http://127.0.0.1:8080/webhook' 2>&1 | tail -3
sleep 2
kubectl -n monitoring logs deploy/dingtalk-bridge --tail=8