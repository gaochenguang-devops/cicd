#!/usr/bin/env bash
set -uo pipefail
echo "=== test-app 里的 Service / Deployment"
kubectl -n test-app get svc,deploy --no-headers 2>/dev/null | awk '{print $1,$2}'

echo "=== Prometheus 里有没有 istio 指标"
curl -s -u monitoring:__GATEWAY_BASIC_PASS__ \
  "http://prometheus.corp.local/api/v1/query?query=count(istio_requests_total)" \
  --resolve prometheus.corp.local:80:192.168.200.210 | head -c 300; echo

echo "=== 生成 90 秒流量（同命名空间内的客户端 Pod，确保 destination 侧指标有数据）"
kubectl -n test-app delete job kiali-traffic --ignore-not-found >/dev/null 2>&1
kubectl -n test-app create job kiali-traffic --image=harbor.corp.local/apps/curl:8.10.1 -- \
  sh -c 'for i in $(seq 1 90); do curl -s -o /dev/null -w "%{http_code} " http://maven-demo:8080/actuator/health; curl -s -o /dev/null http://maven-demo:8080/; sleep 1; done; echo done' 2>&1 | tail -2

sleep 20
kubectl -n test-app get pod -l job-name=kiali-traffic -o wide --no-headers

echo "=== 等 60s 让指标进入 Prometheus 并流入 Kiali"
sleep 60

echo "=== Kiali 图（test-app / 5m）"
curl -sk --resolve kiali.corp.local:443:192.168.200.210 -u monitoring:__GATEWAY_BASIC_PASS__ \
 "https://kiali.corp.local/api/namespaces/graph?namespaces=test-app&graphType=versionedApp&duration=300s&clusterName=Kubernetes" \
 -o /tmp/g.json -w "HTTP %{http_code}\n"
python3 -c "
import json;d=json.load(open('/tmp/g.json'));n=d['elements']['nodes'];e=d['elements']['edges']
print('节点:',len(n),'边:',len(e))
for x in n[:6]: print(' -',x['data'].get('nodeType'),x['data'].get('cluster'),x['data'].get('namespace'),x['data'].get('workload') or x['data'].get('app') or x['data'].get('service'))
for x in e[:4]: print(' *',x['data'].get('source'),'->',x['data'].get('target'),'rps=',x['data'].get('traffic',{}).get('protocol'))
"