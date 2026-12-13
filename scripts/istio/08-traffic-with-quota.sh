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
      containers:
      - name: curl
        image: harbor.corp.local/apps/curl:8.10.1
        command: ["sh","-c"]
        args:
        - |
          for i in $(seq 1 100); do
            curl -s -o /dev/null http://maven-demo:8080/actuator/health
            curl -s -o /dev/null http://maven-demo:8080/
            sleep 1
          done
        resources:
          requests: {cpu: 50m, memory: 32Mi}
          limits:   {cpu: 200m, memory: 128Mi}
EOF
sleep 15
kubectl -n test-app get pod -l app=kiali-traffic --no-headers
echo "=== 再等 60s 让 istio_requests_total 进 Prometheus"
sleep 60

echo "=== Prometheus 侧 istio 指标"
curl -sk -u monitoring:__GATEWAY_BASIC_PASS__ \
  "https://prometheus.corp.local/api/v1/query?query=sum(rate(istio_requests_total%7Bdestination_workload%3D%22maven-demo%22%7D%5B1m%5D))" \
  --resolve prometheus.corp.local:443:192.168.200.210 | head -c 400; echo

echo "=== Kiali 图（test-app / 5m）"
curl -sk --resolve kiali.corp.local:443:192.168.200.210 -u monitoring:__GATEWAY_BASIC_PASS__ \
 "https://kiali.corp.local/api/namespaces/graph?namespaces=test-app&graphType=versionedApp&duration=300s&clusterName=Kubernetes" \
 -o /tmp/g.json -w "HTTP %{http_code}\n"
python3 -c "
import json;d=json.load(open('/tmp/g.json'));n=d['elements']['nodes'];e=d['elements']['edges']
print('节点:',len(n),'边:',len(e))
for x in n[:8]:
    dd=x['data'];print(' -',dd.get('nodeType'),'|',dd.get('namespace'),'|',dd.get('workload') or dd.get('app') or dd.get('service'))
for x in e[:5]:
    dd=x['data'];t=dd.get('traffic',{})
    print(' *',dd.get('source'),'->',dd.get('target'),'|',list(t.keys())[:4])
"