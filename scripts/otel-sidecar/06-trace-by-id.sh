#!/usr/bin/env bash
# 端到端追踪验证：POST /api/checkout 拿到响应里的 trace_id，再去 Tempo 取回整条链路
# 注意：探测 Pod 必须 sidecar.istio.io/inject=false，否则 Job 启动瞬间 istio-proxy 未就绪会 Connection refused
set -uo pipefail

kubectl -n otel-demo delete job otel-probe --ignore-not-found >/dev/null 2>&1
cat <<'EOF' | kubectl apply -f - >/dev/null
apiVersion: batch/v1
kind: Job
metadata: {name: otel-probe, namespace: otel-demo}
spec:
  backoffLimit: 0
  template:
    metadata:
      annotations:
        sidecar.istio.io/inject: "false"
    spec:
      restartPolicy: Never
      containers:
      - name: c
        image: harbor.corp.local/library/busybox:1.36
        command: ["sh","-c"]
        args:
          - |
            sleep 2
            wget -q -O - --header="Content-Type: application/json" \
              --post-data='{"user_id":"probe-user","sku":"SKU-A100","quantity":2,"price":499.0}' \
              "http://api-gateway:8080/api/checkout"
            echo
        resources:
          requests: {cpu: 20m, memory: 16Mi}
          limits:   {cpu: 100m, memory: 64Mi}
EOF
kubectl -n otel-demo wait --for=condition=complete job/otel-probe --timeout=120s >/dev/null 2>&1
RESP=$(kubectl -n otel-demo logs job/otel-probe | grep -o '{.*}' | tail -1)
echo "响应: $RESP"
TID=$(echo "$RESP" | python3 -c 'import sys,json,re
raw=sys.stdin.read()
m=re.search(r"\{.*\}", raw, re.S)
print(json.loads(m.group(0)).get("trace_id","") if m else "")' 2>/dev/null)
[ -z "$TID" ] && { echo "没能从响应里取到 trace_id，终止"; exit 1; }
echo "trace_id: $TID"
sleep 12

kubectl -n monitoring port-forward svc/tempo 13200:3200 >/tmp/tempo-pf.log 2>&1 &
PF=$!
sleep 4
curl -s "http://127.0.0.1:13200/api/traces/$TID" -o /tmp/tr.json
echo "=== Tempo 里的这条 trace"
python3 - <<'PY'
import json
raw = open('/tmp/tr.json').read().strip()
if not raw:
    print("  Tempo 返回空（trace 没落盘）"); raise SystemExit
d = json.loads(raw); b = d.get('batches') or []
if not b:
    print("  Tempo 里没有这条 trace"); raise SystemExit
spans = []
for batch in b:
    attrs = {a['key']: list(a['value'].values())[0] for a in batch['resource']['attributes']}
    svc = attrs.get('service.name', '?')
    for ss in batch.get('scopeSpans', []):
        for sp in ss.get('spans', []):
            spans.append((svc, sp['name'], sp.get('kind')))
print(f"  总 span 数: {len(spans)}；涉及服务: {sorted({s[0] for s in spans})}")
for s in sorted(spans):
    print("   ", f"{s[0]:<18}", "|", f"{s[1]:<34}", "| kind =", s[2])
PY
kill $PF 2>/dev/null

echo "=== 三个 sidecar 累计接收 span（accepted 应为正数且 refused=0）"
for d in api-gateway order-service payment-service; do
  POD=$(kubectl -n otel-demo get pod -l app=$d -o jsonpath='{.items[0].metadata.name}')
  SB=$(crictl pods --namespace otel-demo --name "$POD" -q | head -1)
  PID=$(crictl inspectp "$SB" | python3 -c 'import json,sys;print(json.load(sys.stdin)["info"]["pid"])' 2>/dev/null)
  ACC=$(nsenter -t "$PID" -n curl -s http://127.0.0.1:8888/metrics | grep '^otelcol_receiver_accepted_spans' | awk '{s+=$2} END{print s+0}')
  SENT=$(nsenter -t "$PID" -n curl -s http://127.0.0.1:8888/metrics | grep '^otelcol_exporter_sent_spans' | awk '{s+=$2} END{print s+0}')
  REF=$(nsenter -t "$PID" -n curl -s http://127.0.0.1:8888/metrics | grep '^otelcol_receiver_refused_spans' | awk '{s+=$2} END{print s+0}')
  printf "  %-16s accepted=%-5s sent=%-5s refused=%s\n" "$d" "$ACC" "$SENT" "$REF"
done