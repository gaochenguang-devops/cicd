#!/bin/bash
set -u
CRED=$(tr -d '\n' < /root/.ci/harbor_admin)
B=http://192.168.200.12:30090

echo "=== 镜像 1.0.9 是否存在 ==="
curl -s -m 20 -u "$CRED" "$B/api/v2.0/projects/apps/repositories/maven-demo/artifacts?page_size=3&with_tag=true&with_scan_overview=true" > /tmp/harbor.json
echo "bytes=$(stat -c%s /tmp/harbor.json)"
grep -o '"name":"1\.0\.9-c18fa270bb5e"' /tmp/harbor.json | head -2
grep -o '"digest":"sha256:[a-f0-9]\{8\}' /tmp/harbor.json | head -3
grep -o '"size":[0-9]*' /tmp/harbor.json | head -3

echo ""
echo "=== 当前生产 Pod 镜像与健康 ==="
kubectl -n prod-app get deploy maven-demo -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl -n prod-app get pods -l app.kubernetes.io/name=maven-demo -o custom-columns=NAME:.metadata.name,STATUS:.status.phase,RESTARTS:.status.containerStatuses[0].restartCount --no-headers 2>/dev/null | head -5
echo "helm revision: $(helm -n prod-app list -o json 2>/dev/null | grep -o '"revision":"[0-9]*"' | head -1)"
curl -s -m 10 http://prod.maven-demo.corp.local/healthz 2>/dev/null || true
echo ""
echo "=== 直接探 Pod ==="
POD=$(kubectl -n prod-app get pod -l app.kubernetes.io/name=maven-demo -o jsonpath='{.items[0].metadata.name}')
kubectl -n prod-app exec "$POD" -c maven-demo -- sh -c 'wget -qO- http://127.0.0.1:8080/healthz' 2>/dev/null || echo "exec-probe-skip"