#!/bin/bash
# 部署 ELK 并等待关键组件就绪
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
D=/root/elk

echo "=== apply ==="
kubectl apply -f $D/00-namespace.yaml
kubectl apply -f $D/10-elasticsearch.yaml
kubectl apply -f $D/20-kibana.yaml
kubectl apply -f $D/30-logstash.yaml
kubectl apply -f $D/40-filebeat.yaml

echo ""
echo "=== 等待 ES 就绪（最长 240s）==="
kubectl -n elk rollout status statefulset/elasticsearch --timeout=240s || {
  echo "ES 未就绪，输出诊断："
  kubectl -n elk get pods -o wide
  kubectl -n elk describe pod -l app=elasticsearch | tail -40
  exit 1
}
kubectl -n elk get pods -o wide
echo ""
echo "=== ES 健康 ==="
kubectl -n elk exec statefulset/elasticsearch -- curl -s 'localhost:9200/_cluster/health?pretty' 2>/dev/null | head -20