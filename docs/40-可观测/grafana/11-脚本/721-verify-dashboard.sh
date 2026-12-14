#!/usr/bin/env bash
set -uo pipefail
U=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-user}' | base64 -d)
P=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
echo "  grafana 用户=$U"
kubectl -n monitoring port-forward svc/grafana 13001:3000 >/tmp/pf2.log 2>&1 &
sleep 4
echo "=== 面板表达式（Grafana 实际加载的版本）==="
curl -s -u "$U:$P" "http://127.0.0.1:13001/api/dashboards/uid/alerting-overview" \
 | python3 -c '
import sys,json
d=json.load(sys.stdin)
if "dashboard" not in d: print("  ",str(d)[:200]); raise SystemExit
print("  version =",d["dashboard"].get("version"))
for p in d["dashboard"]["panels"]:
    if p.get("title") in ("Firing 总数","Critical","Warning","告警明细"):
        print("  %-10s expr=%s instant=%s noValue=%s"%(p["title"],
            [t.get("expr") for t in p.get("targets",[])],
            [t.get("instant") for t in p.get("targets",[])],
            (p.get("fieldConfig",{}).get("defaults",{}) or {}).get("noValue")))
'
echo "=== prometheus 侧当前值（应为 0）==="
curl -s -u "$U:$P" "http://127.0.0.1:13001/api/datasources" | python3 -c '
import sys,json
for d in json.load(sys.stdin): print("  数据源:",d["name"],d["type"],d.get("uid"))'
kill %1 2>/dev/null