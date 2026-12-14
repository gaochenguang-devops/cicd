#!/bin/bash
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
echo "=== namespaces ==="
kubectl get ns --no-headers --request-timeout=15s 2>&1 | awk '{print $1}' | sort | head -40
echo ""
echo "=== helm releases ==="
helm list -A --short --kube-timeout 15s 2>&1 | head -40
echo ""
echo "=== podman ==="
podman ps --format '{{.Names}}' 2>&1 | head -20
echo ""
echo "=== /root/.ci 凭据文件 ==="
ls -1 /root/.ci/ 2>/dev/null | grep -vE '\.sh$|\.log$|\.xml$|\.json$|\.groovy$' | head -40