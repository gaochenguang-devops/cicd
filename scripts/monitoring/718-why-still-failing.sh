#!/usr/bin/env bash
set -uo pipefail
echo "=== 失败计数（当前值）==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query?query=sum%20by%20(integration)(alertmanager_notifications_failed_total)" \
 | python3 -c '
import sys,json
for r in json.load(sys.stdin)["data"]["result"]:
    print("  ",r["metric"].get("integration"),"=",r["value"][1])'
sleep 45
echo "=== 45 秒后 ==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query?query=sum%20by%20(integration)(alertmanager_notifications_failed_total)" \
 | python3 -c '
import sys,json
for r in json.load(sys.stdin)["data"]["result"]:
    print("  ",r["metric"].get("integration"),"=",r["value"][1])'
echo
echo "=== rate 现值 ==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query?query=sum%20by%20(integration)(rate(alertmanager_notifications_failed_total%5B10m%5D))" \
 | python3 -c '
import sys,json
for r in json.load(sys.stdin)["data"]["result"]:
    print("  ",r["metric"].get("integration"),"=",r["value"][1])'
echo
echo "=== Alertmanager 最近通知日志（只看 warn/error）==="
kubectl -n monitoring logs deploy/alertmanager --since=8m | grep -iE "notify|error" | tail -6
echo
echo "=== bridge 最近日志 ==="
kubectl -n monitoring logs deploy/dingtalk-bridge --since=12m | tail -8