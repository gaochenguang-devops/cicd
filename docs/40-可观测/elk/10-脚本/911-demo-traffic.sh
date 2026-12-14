#!/bin/bash
# 演示：造真实业务日志，然后在 ES 里按命名空间/Pod/关键词检索
set -u
ES=http://127.0.0.1:30200

echo "=== 0. 生产实例现状 ==="
kubectl -n prod-app get pod -o wide 2>/dev/null | head -5

echo "=== 1. 造流量（20 次正常请求 + 3 次 404） ==="
for i in $(seq 1 20); do
  curl -s -o /dev/null -m 3 -H 'Host: prod.maven-demo.corp.local' http://192.168.200.12/healthz
  curl -s -o /dev/null -m 3 -H 'Host: prod.maven-demo.corp.local' "http://192.168.200.12/api/order?id=$i"
done
for i in $(seq 1 3); do
  curl -s -o /dev/null -m 3 -H 'Host: prod.maven-demo.corp.local' "http://192.168.200.12/api/not-exist-$i"
done
echo "traffic sent"

sleep 15
echo ""
echo "=== 2. prod-app 最近 5 条日志 ==="
curl -s -X POST "$ES/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{
  "size": 5, "sort":[{"@timestamp":"desc"}],
  "query": {"term": {"kubernetes.namespace": "prod-app"}},
  "_source": ["@timestamp","kubernetes.pod.name","kubernetes.container.name","message"]
}' | python3 -c "
import sys,json
d=json.load(sys.stdin)
hits=d.get('hits',{}).get('hits',[])
print('total =', d.get('hits',{}).get('total'))
for h in hits:
    s=h['_source']; k=s.get('kubernetes',{})
    print(f\"{s['@timestamp'][:19]}  {k.get('pod',{}).get('name')}  {k.get('container',{}).get('name')}  {str(s.get('message'))[:120]}\")
"
echo ""
echo "=== 3. 全集群 ERROR/WARN 关键字检索（近 30 分钟） ==="
curl -s -X POST "$ES/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{
  "size": 3, "sort":[{"@timestamp":"desc"}],
  "query": {"bool": {"filter": [{"range": {"@timestamp": {"gte": "now-30m"}}}],
                     "should": [{"match_phrase": {"message": "ERROR"}},{"match_phrase": {"message": "WARN"}}],
                     "minimum_should_match": 1}},
  "_source": ["@timestamp","kubernetes.namespace","kubernetes.pod.name","message"]
}' | python3 -c "
import sys,json
d=json.load(sys.stdin)
tot=d.get('hits',{}).get('total',{})
print('hits total =', tot)
for h in d.get('hits',{}).get('hits',[]):
    s=h['_source']; k=s.get('kubernetes',{})
    print(f\"{s['@timestamp'][:19]}  {k.get('namespace')}/{k.get('pod',{}).get('name')}  {str(s.get('message'))[:110]}\")
"