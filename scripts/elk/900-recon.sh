#!/bin/bash
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
echo "=== 节点资源 ==="
kubectl top node --no-headers 2>/dev/null || echo "metrics 不可用"
free -g | sed -n '1,3p'
echo "CPU 核数: $(nproc)"
echo ""
echo "=== 节点已分配 requests ==="
kubectl describe node --no-headers 2>/dev/null | grep -A6 "Allocated resources" | head -10
echo ""
echo "=== 存储类 ==="
kubectl get sc --no-headers 2>/dev/null
echo ""
echo "=== 现有 Pod 数 ==="
kubectl get pods -A --no-headers 2>/dev/null | wc -l
echo ""
echo "=== 磁盘 ==="
df -h / /var/lib/longhorn 2>/dev/null | head -4
echo ""
echo "=== 是否已有 es/kibana/logstash 痕迹 ==="
kubectl get pods -A 2>/dev/null | grep -iE "elastic|kibana|logstash|filebeat" | head -5 || echo none
echo ""
echo "=== 镜像源可达性 ==="
for r in docker.io registry-1.docker.io harbor.corp.local; do
  printf "%-24s %s\n" "$r" "$(getent hosts $r | awk '{print $1}' | head -1)"
done
echo ""
echo "=== Harbor 里已有的 elastic 镜像 ==="
curl -s -m 10 -u "admin:__HARBOR_ADMIN_PASS__" "http://127.0.0.1:30090/api/v2.0/projects/library/repositories?page_size=100&q=name=~elastic" | grep -o '"name":"[^"]*"' | head -10
curl -s -m 10 -u "admin:__HARBOR_ADMIN_PASS__" "http://127.0.0.1:30090/api/v2.0/projects/library/repositories?page_size=100&q=name=~kibana" | grep -o '"name":"[^"]*"' | head -5