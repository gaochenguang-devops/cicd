#!/usr/bin/env bash
set -uo pipefail
Q() { echo "--- $1"; kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query?query=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "$1")" \
 | python3 -c '
import sys,json
d=json.load(sys.stdin)
if d.get("status")!="success": print("  ERR",str(d)[:300]); raise SystemExit
r=d["data"]["result"]
if not r: print("  (空向量)")
for x in r: print("  ",{k:v for k,v in x["metric"].items() if k in ("alertname","alertstate","severity","instance","state")},"=",x["value"][1])
'; }
Q 'ALERTS{alertstate="firing"}'
Q 'count(ALERTS{alertstate="firing"})'
Q 'alertmanager_alerts'
Q 'alertmanager_alerts{state="active"}'
Q 'count by (state)(alertmanager_alerts)'
echo
echo "=== Grafana 数据源 ==="
kubectl -n monitoring get cm grafana-datasource -o json | python3 -c '
import sys,json
d=json.load(sys.stdin)["data"]
for k,v in d.items():
    print("---",k)
    for line in v.splitlines():
        if any(w in line for w in ("name:","url:","type:","datasource")):
            print("   ",line.strip())'