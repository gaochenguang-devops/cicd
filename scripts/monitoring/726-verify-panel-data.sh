#!/usr/bin/env bash
set -uo pipefail
echo "=== dashboard provider 配置（updateIntervalSeconds）==="
kubectl -n monitoring get cm -o name | while read -r c; do
  kubectl -n monitoring get "$c" -o json 2>/dev/null | grep -l "updateIntervalSeconds" >/dev/null 2>&1 && echo "$c"
done
kubectl -n monitoring get cm grafana-dashboards-provider -o yaml 2>/dev/null | head -30 || true

U=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-user}' | base64 -d)
P=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
kubectl -n monitoring port-forward svc/grafana 13003:3000 >/tmp/pf4.log 2>&1 &
sleep 4

echo "=== 用 Grafana 的 /api/ds/query 实跑这两个面板的查询 ==="
Q1='100 * (1 - (node_filesystem_avail_bytes{cluster=~"corp-single-node",fstype=~"ext4|xfs",mountpoint!~"/run/.*|/var/lib/kubelet/.*"} / node_filesystem_size_bytes{cluster=~"corp-single-node",fstype=~"ext4|xfs",mountpoint!~"/run/.*|/var/lib/kubelet/.*"})) * on(instance) group_left(nodename) node_uname_info{nodename=~".*"}'
Q2='100 * (1 - (node_filesystem_files_free{cluster=~"corp-single-node",fstype=~"ext4|xfs",mountpoint!~"/run/.*|/var/lib/kubelet/.*"} / node_filesystem_files{cluster=~"corp-single-node",fstype=~"ext4|xfs",mountpoint!~"/run/.*|/var/lib/kubelet/.*"})) * on(instance) group_left(nodename) node_uname_info{nodename=~".*"}'

python3 - "$Q1" "$Q2" <<'PY' > /tmp/dsq.json
import json,sys
q1,q2=sys.argv[1],sys.argv[2]
body={"from":"now-1h","to":"now","queries":[
 {"refId":"A","datasource":{"type":"prometheus","uid":"prom-main"},"expr":q1,"instant":True},
 {"refId":"B","datasource":{"type":"prometheus","uid":"prom-main"},"expr":q2,"instant":True}]}
open("/tmp/dsq.json","w").write(json.dumps(body))
PY
curl -s -u "$U:$P" -H "Content-Type: application/json" -X POST \
  --data @/tmp/dsq.json "http://127.0.0.1:13003/api/ds/query" | python3 -c '
import sys,json
r=json.load(sys.stdin)
for ref in ("A","B"):
    res=r["results"].get(ref,{})
    if res.get("error"): print("  ",ref,"❌",res["error"]); continue
    frames=res.get("frames",[])
    n=0
    for f in frames:
        for v in f["data"]["values"]:
            n=max(n,len(v))
    print("  ",ref,"✅ 行数:",n,"状态:",res.get("status"))
'
kill %1 2>/dev/null