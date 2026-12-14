#!/usr/bin/env bash
set -uo pipefail
TOKEN=$(kubectl -n istio-system create token kiali --duration=24h)

echo "=== 直连 Pod（port-forward）测试"
kubectl -n istio-system port-forward svc/kiali 20001:20001 >/tmp/pf.log 2>&1 &
PF=$!
sleep 4
echo "-- 无 token:"; curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:20001/api/status
echo "-- 带 token:"; curl -s -o /tmp/s1.json -w "%{http_code}\n" -H "Authorization: Bearer $TOKEN" http://127.0.0.1:20001/api/status
head -c 300 /tmp/s1.json; echo
kill $PF 2>/dev/null

echo "=== 经网关测试"
echo "-- 带 token:"; curl -sk -o /tmp/s2.json -w "%{http_code}\n" --resolve kiali.corp.local:443:192.168.200.210 -H "Authorization: Bearer $TOKEN" https://kiali.corp.local/api/status
head -c 300 /tmp/s2.json; echo

echo "=== Kiali 日志中与认证相关"
kubectl -n istio-system logs deploy/kiali --tail=80 | grep -iE "auth|token|401|unauthor" | tail -10