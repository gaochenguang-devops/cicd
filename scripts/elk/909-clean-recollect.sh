#!/bin/bash
# 彻底清理旧索引（无元数据），按新配置重新采一遍
set -u
ES=http://127.0.0.1:30200

echo "=== 1. 逐个删除 k8s-logs-* 索引（ES 默认禁止通配符删除） ==="
for idx in $(curl -s "$ES/_cat/indices/k8s-logs-*?h=index"); do
  echo -n "delete $idx -> "
  curl -s -X DELETE "$ES/$idx"; echo
done

echo "=== 2. 重置 Filebeat 采集进度 ==="
kubectl -n elk delete pod -l app=filebeat --wait=true --timeout=60s
sleep 3
rm -rf /var/lib/filebeat-data/registry /var/lib/filebeat-data/diskqueue
kubectl -n elk rollout status ds/filebeat --timeout=120s

echo "=== 3. 等 45s 让数据进来 ==="
sleep 45
curl -s "$ES/_cat/indices/k8s-logs-*?v&h=health,index,docs.count,store.size"
echo ""
echo "=== 4. 抽样一条，确认 kubernetes.* 齐全 ==="
curl -s "$ES/k8s-logs-*/_search?size=1&sort=@timestamp:desc" | python3 -c "
import sys,json
d=json.load(sys.stdin)
for h in d['hits']['hits']:
    s=h['_source']
    print('index:', h['_index'])
    print('kubernetes:', json.dumps(s.get('kubernetes'), ensure_ascii=False))
    print('message:', str(s.get('message'))[:160])
"
echo ""
echo "=== 5. 按命名空间聚合（Kibana 里同样的查询） ==="
curl -s "$ES/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{
  "size":0, "aggs":{"ns":{"terms":{"field":"kubernetes.namespace","size":12}}}
}' | python3 -c "
import sys,json
d=json.load(sys.stdin)
for b in d['aggregations']['ns']['buckets']:
    print(f\"{b['key']:<24} {b['doc_count']}\")
"