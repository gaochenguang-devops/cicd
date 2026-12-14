#!/usr/bin/env bash
# 验证 sidecar 链路：造流量 → 停掉 DaemonSet → 再造流量 → 看 Tempo 是否仍有新 trace
set -uo pipefail

traffic() {
  local tag=$1
  kubectl -n otel-demo delete job otel-probe --ignore-not-found >/dev/null 2>&1
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: batch/v1
kind: Job
metadata: {name: otel-probe, namespace: otel-demo}
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
      - name: c
        image: harbor.corp.local/library/busybox:1.36
        command: ["sh","-c"]
        args:
          - |
            i=0
            while [ \$i -lt 20 ]; do
              id=$tag\$i
              wget -q -O /dev/null "http://api-gateway:8080/api/checkout?user_id=\$id&amount=100"
              i=\$((i+1))
            done
        resources:
          requests: {cpu: 20m, memory: 16Mi}
          limits:   {cpu: 100m, memory: 64Mi}
EOF
  kubectl -n otel-demo wait --for=condition=complete job/otel-probe --timeout=120s >/dev/null 2>&1
  echo "  流量已发（tag=$tag）"
}

tempo_latest() {
  kubectl -n monitoring port-forward svc/tempo 13200:3200 >/tmp/tempo-pf.log 2>&1 &
  local pf=$!
  sleep 4
  curl -s "http://127.0.0.1:13200/api/search?limit=5" -o /tmp/t.json
  python3 - <<'PY'
import json
d = json.load(open('/tmp/t.json'))
tr = d.get('traces') or []
print(f"  Tempo 返回 {len(tr)} 条：")
for t in tr[:5]:
    print("   ", t.get('rootServiceName'), '|', t.get('rootTraceName'), '|', t.get('traceID')[:12], '|', t.get('startTimeUnixNano'))
PY
  kill $pf 2>/dev/null
}

echo "=== 步骤 1：sidecar 在，DaemonSet 也在（对照组）"
traffic a
tempo_latest

echo
echo "=== 步骤 2：把 DaemonSet 缩到 0（如果 trace 还来，就证明走的是 sidecar）"
kubectl -n monitoring scale ds otel-collector --replicas=0
kubectl -n monitoring rollout status ds/otel-collector --timeout=60s 2>/dev/null | tail -1
sleep 5
kubectl -n monitoring get pod -l app=otel-collector --no-headers || echo "  DaemonSet Pod 已为 0"
traffic b
echo "  等 15s 让 batch 刷出去"
sleep 15
tempo_latest

echo
echo "=== 步骤 3：恢复 DaemonSet"
kubectl -n monitoring scale ds otel-collector --replicas=1
kubectl -n monitoring rollout status ds/otel-collector --timeout=120s | tail -1