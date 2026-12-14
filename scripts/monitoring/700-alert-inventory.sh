#!/usr/bin/env bash
set -uo pipefail
echo "=== 1. Alertmanager 当前告警 ==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:alertmanager:9093/proxy/api/v2/alerts" \
 | python3 -c '
import sys,json
a=json.load(sys.stdin)
print("  总数:",len(a))
from collections import Counter
c=Counter(x["labels"].get("alertname") for x in a)
for k,v in c.most_common(): print("  ",v,k)
'
echo
echo "=== 2. Prometheus 规则总览（按组）==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/rules" \
 | python3 -c '
import sys,json
d=json.load(sys.stdin)["data"]["groups"]
for g in d:
    print("  [%s] %s  规则数=%d" % (g.get("file"),g["name"],len(g["rules"])))
'