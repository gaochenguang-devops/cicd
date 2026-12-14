#!/usr/bin/env bash
# otel-demo 下单冒烟：产生一条真实跨服务 trace，并回查 trace_id
# 用法：在服务器上直接跑（宿主机可访问 ClusterIP）
set -uo pipefail

IP=$(kubectl -n otel-demo get svc api-gateway -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
if [ -z "$IP" ]; then echo "FAIL: 拿不到 api-gateway Service"; exit 1; fi
echo "api-gateway ClusterIP: $IP:8080"

BODY='{"user_id":"u1","sku":"SKU-B200","quantity":1,"price":199}'
echo "--- /healthz"
curl -s -m 5 -o /dev/null -w 'http_code=%{http_code}\n' "http://$IP:8080/healthz"

echo "--- POST /api/checkout"
RESP=$(curl -s -m 20 -X POST -H 'Content-Type: application/json' -d "$BODY" "http://$IP:8080/api/checkout")
echo "$RESP"

TID=$(printf '%s' "$RESP" | sed -n 's/.*"trace_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
if [ -n "$TID" ]; then
  echo "trace_id=$TID"
  echo "--- Jaeger 回查（应能查到这条 trace）"
  J=$(kubectl -n tracing get svc jaeger -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}' 2>/dev/null)
  OUT=$(curl -s -m 10 "http://$J/api/traces/$TID")
  if [ -z "$OUT" ] || [ "$OUT" = "{}" ]; then
    echo "（Jaeger API 暂时查不到该 trace：采样或落库延迟，用下面的 UI 链接看）"
  else
    printf '%s' "$OUT" | head -c 300; echo
  fi
  echo "浏览器看链路：https://jaeger.corp.local/trace/$TID"
else
  echo "WARN: 响应里没有 trace_id，检查 OTel Collector 是否在线"
fi
