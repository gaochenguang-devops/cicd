#!/bin/bash
# ELK 收尾：索引模板调 green、建 Kibana data view、造真实日志并回查
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
ES=http://127.0.0.1:30200
# Kibana 已于 2026-12-11 收成 ClusterIP，唯一入口是 gateway 域名；脚本内仍用集群内 Service 访问
KB=http://kibana.elk.svc.cluster.local:5601

echo "=== 1. 索引模板：单节点必须 replicas=0 ==="
curl -s -X PUT "$ES/_index_template/k8s-logs" -H 'Content-Type: application/json' -d '{
  "index_patterns": ["k8s-logs-*"],
  "priority": 200,
  "template": {
    "settings": {
      "number_of_shards": 1,
      "number_of_replicas": 0,
      "refresh_interval": "5s",
      "index.lifecycle.name": "k8s-logs-7d"
    }
  }
}' | head -c 200; echo

echo "=== 2. ILM 策略：7 天滚动删除 ==="
curl -s -X PUT "$ES/_ilm/policy/k8s-logs-7d" -H 'Content-Type: application/json' -d '{
  "policy": {
    "phases": {
      "hot":    {"min_age": "0ms", "actions": {"set_priority": {"priority": 100}}},
      "delete": {"min_age": "7d",  "actions": {"delete": {}}}
    }
  }
}' | head -c 200; echo

echo "=== 3. 已有索引补齐 replicas=0 + 挂 ILM ==="
curl -s -X PUT "$ES/k8s-logs-*/_settings" -H 'Content-Type: application/json' -d '{
  "index": {"number_of_replicas": 0, "lifecycle": {"name": "k8s-logs-7d"}}
}' | head -c 200; echo
sleep 5
curl -s "$ES/_cat/indices/k8s-logs-*?v&h=health,index,docs.count,store.size"

echo ""
echo "=== 4. Kibana data view ==="
curl -s -X POST "$KB/api/data_views/data_view" \
  -H 'kbn-xsrf: true' -H 'Content-Type: application/json' \
  -d '{"data_view":{"title":"k8s-logs-*","name":"K8s 容器日志","timeFieldName":"@timestamp"}}' | head -c 300; echo

echo ""
echo "=== 5. 造真实流量（maven-demo 生产实例）==="
for i in $(seq 1 15); do
  curl -s -o /dev/null -H 'Host: prod.maven-demo.corp.local' http://192.168.200.12/healthz
  curl -s -o /dev/null -H 'Host: prod.maven-demo.corp.local' "http://192.168.200.12/api/order?id=$i"
done
# 故意打一个不存在的路径，让日志里出现 404，便于演示按 status 过滤
for i in $(seq 1 3); do curl -s -o /dev/null -H 'Host: prod.maven-demo.corp.local' "http://192.168.200.12/api/not-exist-$i"; done
echo "done"

sleep 12
echo ""
echo "=== 6. 回查：最近 3 条 maven-demo 日志 ==="
curl -s -X POST "$ES/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{
  "size": 3,
  "sort": [{"@timestamp": "desc"}],
  "query": {"bool": {"filter": [{"match_phrase": {"kubernetes.pod.name": "maven-demo"}}]}},
  "_source": ["@timestamp", "message", "kubernetes.namespace", "kubernetes.pod.name", "kubernetes.container.name"]
}' | head -c 1500