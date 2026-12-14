#!/usr/bin/env bash
# 三个 sidecar 的收发计数 + Tempo 里一条完整跨服务 trace
set -uo pipefail

echo "=== 各 sidecar 的 span 收发计数"
for d in api-gateway order-service payment-service; do
  POD=$(kubectl -n otel-demo get pod -l app=$d -o jsonpath='{.items[0].metadata.name}')
  SB=$(crictl pods --namespace otel-demo --name "$POD" -q | head -1)
  PID=$(crictl inspectp "$SB" | python3 -c 'import json,sys;print(json.load(sys.stdin)["info"]["pid"])')
  nsenter -t "$PID" -n curl -s http://127.0.0.1:8888/metrics 2>/dev/null > /tmp/m.txt
  echo "-- $d ($POD)"
  grep -E "^otelcol_receiver_accepted_spans|^otelcol_exporter_sent_spans|^otelcol_receiver_refused_spans" /tmp/m.txt \
    | grep -v "^#" | sed 's/{[^}]*}//' | awk '{printf "   %-38s %s\n", $1, $2}'
done

echo
echo "=== Tempo 里 api-gateway 的最近 trace 深度"
kubectl -n monitoring port-forward svc/tempo 13200:3200 >/tmp/tempo-pf.log 2>&1 &
PF=$!
sleep 4
TID=$(curl -s "http://127.0.0.1:13200/api/search?q=%7Bresource.service.name%3D%22api-gateway%22%7D&limit=1" \
  | python3 -c 'import json,sys;d=json.load(sys.stdin);t=d.get("traces") or [];print(t[0]["traceID"] if t else "")')
echo "traceID: ${TID:-（无）}"
if [ -n "$TID" ]; then
  curl -s "http://127.0.0.1:13200/api/traces/$TID" -o /tmp/tr.json
  python3 - <<'PY'
import json
d = json.load(open('/tmp/tr.json'))
b = d['batches']
svc = {}
spans = 0
names = []
for batch in b:
    s = {a['key']: a['value'].get('stringValue') for a in batch['resource']['attributes']}.get('service.name', '?')
    for ss in batch.get('scopeSpans', []):
        for sp in ss.get('spans', []):
            spans += 1
            svc[s] = svc.get(s, 0) + 1
            names.append(f"{s}:{sp['name']}")
print(f"  总 span 数: {spans}")
print(f"  按服务分布: {svc}")
print("  前 12 个 span:")
for n in names[:12]:
    print("   ", n)
PY
fi
kill $PF 2>/dev/null

echo
echo "=== 清理探针 Job"
kubectl -n otel-demo delete job otel-probe --ignore-not-found