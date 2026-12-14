#!/usr/bin/env bash
set -uo pipefail
Q() { kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query?query=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "$1")" \
 | python3 -c '
import sys,json
d=json.load(sys.stdin)
print("  ", end="")
if not d["data"]["result"]: print("(空)")
for r in d["data"]["result"]:
    m=r["metric"]; print({k:v for k,v in m.items() if k in ("instance","alertname","alertstate","integration")},"=",r["value"][1])
'; }
echo "=== podinfo 探针是否还在 ==="; Q 'probe_success{instance=~".*podinfo.*"}'
echo "=== blackbox 目标数 ==="; Q 'count(probe_success{job="blackbox-http"})'
echo "=== 通知失败速率 ==="; Q 'rate(alertmanager_notifications_failed_total[5m])'
echo "=== 通知发送成功速率 ==="; Q 'rate(alertmanager_notifications_total[5m])'
echo
echo "=== 现在时间 / 告警 ==="
date
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:alertmanager:9093/proxy/api/v2/alerts" | python3 -c '
import sys,json
a=json.load(sys.stdin)
print("  活动告警:",len(a))
for x in a: print("   -",x["labels"].get("alertname"),"|",(x.get("annotations") or {}).get("summary","")[:70])'