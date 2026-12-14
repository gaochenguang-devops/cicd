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
  # 注意：svc/jaeger 的 ports[0] 是 4317（OTLP 收数口），不是查询口。
  # 查 trace 必须用 svc/jaeger-ui（:16686），否则 curl 打到 gRPC 端口上会空返回。
  J=$(kubectl -n tracing get svc jaeger-ui -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}' 2>/dev/null)
  # OTel Collector 的 batch processor 默认 10s 才把 span 推给 Jaeger，
  # 所以刚下单立刻查一定 404，这里重试最多 30s。
  OK=0
  for i in 1 2 3 4 5 6 7 8 9 10; do
    OUT=$(curl -s -m 10 "http://$J/api/traces/$TID")
    if printf '%s' "$OUT" | grep -q '"traceID"'; then OK=1; break; fi
    sleep 3
  done
  if [ "$OK" = "1" ]; then
    echo "OK: Jaeger 已收到该 trace（第 $i 次轮询命中）"
    printf '%s' "$OUT" | head -c 300; echo
  else
    echo "（30s 内未在 Jaeger 查到：可能采样丢弃或 collector 出口异常，先看下面 UI 链接）"
  fi
  echo "浏览器看链路：https://jaeger.corp.local/trace/$TID"
else
  echo "WARN: 响应里没有 trace_id，检查 OTel Collector 是否在线"
fi
