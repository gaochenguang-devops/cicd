#!/usr/bin/env bash
set -uo pipefail
cd /tmp/verify84/maven-demo-1.2.4-d9285c0ebc02
echo "=== md5sum -c 全量统计 ==="
md5sum -c md5sum.txt > /tmp/md5chk.txt 2>&1
echo "  OK   = $(grep -c ': OK$' /tmp/md5chk.txt)"
echo "  FAIL = $(grep -c 'FAILED' /tmp/md5chk.txt || true)"
echo "  文件数 = $(grep -c . md5sum.txt)"
echo "=== lib 与 bin ==="
ls -l lib bin
echo "=== VERSION ==="
cat VERSION
echo "=== 生产 Pod 实况 ==="
kubectl -n prod-app get pods -l app=maven-demo -o wide
kubectl -n prod-app get svc maven-demo -o wide
POD=$(kubectl -n prod-app get pods -l app=maven-demo -o name | head -1 | cut -d/ -f2)
[ -z "$POD" ] && POD=$(kubectl -n prod-app get pods --no-headers | awk '$1 ~ /maven-demo/ {print $1; exit}')
echo "  pod=$POD"
kubectl -n prod-app exec "$POD" -c maven-demo -- wget -qO- http://127.0.0.1:8080/ 2>/dev/null || kubectl -n prod-app exec "$POD" -- sh -c 'curl -s http://127.0.0.1:8080/ 2>/dev/null || wget -qO- http://127.0.0.1:8080/'
echo
echo "=== Helm 版本历史 ==="
helm -n prod-app history maven-demo 2>/dev/null | tail -4