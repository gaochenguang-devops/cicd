#!/usr/bin/env bash
# 直接读 sidecar 自己的 /metrics（监听 127.0.0.1:8888），证明 span 是从 sidecar 收进来又发出去的
# 为什么用 nsenter：collector 镜像是 distroless，没 shell 也没 curl，kubectl exec 进不去
set -uo pipefail

POD=$(kubectl -n otel-demo get pod -l app=api-gateway -o jsonpath='{.items[0].metadata.name}')
echo "Pod: $POD"

SB=$(crictl pods --namespace otel-demo --name "$POD" -q | head -1)
echo "Sandbox: $SB"
PID=$(crictl inspectp "$SB" | python3 -c 'import json,sys;print(json.load(sys.stdin)["info"]["pid"])')
echo "Sandbox PID: $PID"

echo
echo "=== sidecar 自身指标（otelcol_*）"
nsenter -t "$PID" -n curl -s http://127.0.0.1:8888/metrics > /tmp/sc.metrics 2>/dev/null
if [ -s /tmp/sc.metrics ]; then
  grep -E "^otelcol_receiver_accepted_spans|^otelcol_receiver_refused_spans|^otelcol_exporter_sent_spans|^otelcol_exporter_send_failed_spans|^otelcol_exporter_queue_size" /tmp/sc.metrics \
    | grep -v "^#" | sed 's/{[^}]*}//' | awk '{print "  "$1" "$2}'
else
  echo "  !! 取不到指标（可能 8888 未开或 nsenter 权限不足）"
fi

echo
echo "=== 再打 10 个请求，看 accepted_spans 是否增长"
before=$(grep -E '^otelcol_receiver_accepted_spans' /tmp/sc.metrics | grep -v "^#" | awk '{s+=$2} END {print s+0}')
for i in $(seq 1 10); do
  kubectl -n otel-demo exec deploy/api-gateway -c api-gateway -- wget -q -O /dev/null "http://127.0.0.1:8080/api/checkout?user_id=probe$i&amount=100" 2>/dev/null \
    || true
done
sleep 6
nsenter -t "$PID" -n curl -s http://127.0.0.1:8888/metrics > /tmp/sc2.metrics 2>/dev/null
after=$(grep -E '^otelcol_receiver_accepted_spans' /tmp/sc2.metrics | grep -v "^#" | awk '{s+=$2} END {print s+0}')
echo "  accepted_spans: before=$before after=$after  (增量=$((after-before)))"