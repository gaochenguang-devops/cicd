#!/usr/bin/env bash
set -uo pipefail
kubectl -n test-app delete job kiali-traffic --ignore-not-found >/dev/null 2>&1
cat <<'EOF' | kubectl apply -f -
apiVersion: batch/v1
kind: Job
metadata:
  name: kiali-traffic
  namespace: test-app
spec:
  backoffLimit: 0
  template:
    metadata:
      labels: {app: kiali-traffic}
    spec:
      restartPolicy: Never
      imagePullSecrets: [{name: harbor-regcred}]
      containers:
      - name: wget
        image: harbor.corp.local/library/busybox:1.36
        command: ["sh","-c"]
        args:
        - |
          for i in $(seq 1 120); do
            wget -q -O /dev/null http://maven-demo:8080/actuator/health
            wget -q -O /dev/null http://maven-demo:8080/
            sleep 1
          done
        resources:
          requests: {cpu: 50m, memory: 32Mi}
          limits:   {cpu: 200m, memory: 128Mi}
EOF
sleep 20
kubectl -n test-app get pod -l app=kiali-traffic --no-headers
echo "=== 等 90s 让指标进入 Prometheus"
sleep 90
kubectl -n test-app get pod -l app=kiali-traffic --no-headers

echo "=== Prometheus: maven-demo 目标侧 QPS"
curl -sk -u monitoring:__GATEWAY_BASIC_PASS__ \
  "https://prometheus.corp.local/api/v1/query?query=sum(rate(istio_requests_total%7Bdestination_workload%3D%22maven-demo%22%7D%5B1m%5D))" \
  --resolve prometheus.corp.local:443:192.168.200.210 -o /tmp/q.json
python3 -c "
import json;d=json.load(open('/tmp/q.json'));r=d['data']['result'];print('QPS:', r[0]['value'][1] if r else 'no data')"

echo "=== Kiali 图（test-app / 10m）"
curl -sk --resolve kiali.corp.local:443:192.168.200.210 -u monitoring:__GATEWAY_BASIC_PASS__ \
 "https://kiali.corp.local/api/namespaces/graph?namespaces=test-app&graphType=versionedApp&duration=600s&clusterName=Kubernetes" \
 -o /tmp/g.json -w "HTTP %{http_code}\n"
python3 -c "
import json;d=json.load(open('/tmp/g.json'));n=d['elements']['nodes'];e=d['elements']['edges']
print('节点:',len(n),'边:',len(e))
for x in n[:8]:
    dd=x['data'];print(' -',dd.get('nodeType'),'|',dd.get('namespace'),'|',dd.get('workload') or dd.get('app') or dd.get('service'))
for x in e[:5]:
    dd=x['data'];print(' *',dd.get('source'),'->',dd.get('target'),'|',{k:round(v,3) for k,v in (dd.get('traffic') or {}).items() if isinstance(v,(int,float))})
"