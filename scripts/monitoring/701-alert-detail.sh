#!/usr/bin/env bash
set -uo pipefail
echo "=== 告警明细 ==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:alertmanager:9093/proxy/api/v2/alerts" \
 | python3 -c '
import sys,json
a=json.load(sys.stdin)
for x in a:
    L=x["labels"]
    print("-",x["labels"].get("alertname"),"| severity=",L.get("severity"),"| ns=",L.get("namespace"),"| pod=",L.get("pod"),"| job=",L.get("job"))
    print("  since",x.get("startsAt"),"| summary:",(x.get("annotations") or {}).get("summary","")[:120])
'
echo
echo "=== 全部规则名（含状态）==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/rules" \
 | python3 -c '
import sys,json
for g in json.load(sys.stdin)["data"]["groups"]:
    print("["+g["name"]+"]")
    for r in g["rules"]:
        al=r.get("alerts") or []
        st="FIRING" if any(x["state"]=="firing" for x in al) else ("PENDING" if al else "ok")
        print("   %-42s %-8s %s" % (r.get("name"), st, (r.get("expr") or "").replace("\n"," ")[:110]))
'