#!/usr/bin/env bash
set -uo pipefail
POD=$(kubectl -n argocd get pod -l app.kubernetes.io/name=argocd-server -o jsonpath='{.items[0].metadata.name}')
echo "pod=$POD"
pkill -f "port-forward" 2>/dev/null
sleep 1
kubectl -n argocd port-forward "pod/$POD" 18081:8080 >/tmp/pf-argo.log 2>&1 &
PF=$!
sleep 6
echo "--- pf log"; head -3 /tmp/pf-argo.log
echo "--- healthz"
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:18081/healthz
echo "--- login"
RESP=$(curl -s -X POST http://127.0.0.1:18081/api/v1/session -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"__ARGOCD_ADMIN_PASS__"}')
echo "$RESP" | head -c 200; echo
echo "$RESP" | python3 -c 'import json,sys;print("token 长度", len(json.load(sys.stdin).get("token","")))' 2>/dev/null
kill $PF 2>/dev/null