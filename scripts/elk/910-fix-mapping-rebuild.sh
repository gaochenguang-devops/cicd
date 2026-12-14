#!/bin/bash
# 根治 1：kubernetes.* 被动态映射成 text 导致 Kibana 无法聚合/过滤
# 根治 2：重建干净索引，保证所有文档都带元数据
set -u
ES=http://127.0.0.1:30200

cat > /tmp/k8s-logs-template.json <<'EOF'
{
  "index_patterns": ["k8s-logs-*"],
  "priority": 300,
  "template": {
    "settings": {
      "number_of_shards": 1,
      "number_of_replicas": 0,
      "refresh_interval": "5s",
      "index.lifecycle.name": "k8s-logs-7d"
    },
    "mappings": {
      "properties": {
        "@timestamp": {"type": "date"},
        "message": {"type": "text"},
        "stream": {"type": "keyword"},
        "kubernetes": {
          "properties": {
            "namespace": {"type": "keyword"},
            "node": {"properties": {"name": {"type": "keyword"}}},
            "pod": {
              "properties": {
                "name": {"type": "keyword"},
                "uid": {"type": "keyword"},
                "ip": {"type": "ip"}
              }
            },
            "container": {"properties": {"name": {"type": "keyword"}}},
            "labels": {"type": "object", "dynamic": true}
          }
        },
        "host": {"properties": {"name": {"type": "keyword"}}},
        "log": {"properties": {"file": {"properties": {"path": {"type": "keyword"}}}}},
        "app": {"type": "object", "dynamic": true}
      }
    }
  }
}
EOF

echo "=== 1. 覆盖索引模板（keyword 映射 + ILM） ==="
curl -s -X PUT "$ES/_index_template/k8s-logs" -H 'Content-Type: application/json' -d @/tmp/k8s-logs-template.json; echo

echo "=== 2. 删除全部旧索引 ==="
for idx in $(curl -s "$ES/_cat/indices/k8s-logs-*?h=index"); do
  curl -s -X DELETE "$ES/$idx" >/dev/null && echo "deleted $idx"
done

echo "=== 3. 重置 Filebeat 进度并重启 ==="
kubectl -n elk delete pod -l app=filebeat --wait=true --timeout=60s
sleep 3
rm -rf /var/lib/filebeat-data/registry /var/lib/filebeat-data/diskqueue
kubectl -n elk rollout status ds/filebeat --timeout=120s

echo "=== 4. 等 60s ==="
sleep 60

echo "=== 5. 索引与 mapping 校验 ==="
curl -s "$ES/_cat/indices/k8s-logs-*?v&h=health,index,docs.count,store.size"
echo ""
curl -s "$ES/k8s-logs-*/_mapping" | python3 -c "
import sys,json
d=json.load(sys.stdin)
for idx,v in d.items():
    p=v['mappings']['properties']
    print(idx, '->', 'kubernetes.namespace =', p.get('kubernetes',{}).get('properties',{}).get('namespace',{}).get('type'))
    break
"
echo "=== 6. 按命名空间聚合 ==="
curl -s -X POST "$ES/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{"size":0,"aggs":{"ns":{"terms":{"field":"kubernetes.namespace","size":12}}}}' | python3 -c "
import sys,json
d=json.load(sys.stdin)
if 'aggregations' not in d:
    print('ERR', json.dumps(d)[:400]); raise SystemExit
for b in d['aggregations']['ns']['buckets']:
    print(f\"{b['key']:<22} {b['doc_count']}\")
"