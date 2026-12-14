#!/usr/bin/env bash
set -uo pipefail
F=/root/mon-verify/home-overview.json
python3 - "$F" <<'PY'
import json,sys,io
p=sys.argv[1]
j=json.load(io.open(p,encoding="utf-8"))
print("  待下发: version=%s uid=%s panels=%d"%(j.get("version"),j.get("uid"),len(j["panels"])))
patch={"data":{"home-overview.json":json.dumps(j,ensure_ascii=False,indent=2)}}
io.open("/root/mon-verify/home-patch.json","w",encoding="utf-8").write(json.dumps(patch,ensure_ascii=False))
PY
kubectl patch cm grafana-dashboards -n monitoring --type merge -p "$(cat /root/mon-verify/home-patch.json)" || exit 1
echo "  key 数: $(kubectl -n monitoring get cm grafana-dashboards -o json | python3 -c 'import sys,json;print(len(json.load(sys.stdin)["data"]))')"
echo "  等 Grafana dashboard provider 重新加载（约 20s）"
sleep 22
U=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-user}' | base64 -d)
P=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
kubectl -n monitoring port-forward svc/grafana 13002:3000 >/tmp/pf3.log 2>&1 &
sleep 4
curl -s -u "$U:$P" "http://127.0.0.1:13002/api/dashboards/uid/home-overview" | python3 -c '
import sys,json
d=json.load(sys.stdin).get("dashboard")
if not d: print("  ❌ 取不到看板"); raise SystemExit
print("  Grafana 里 version =",d.get("version"))
for p in d["panels"]:
    if p.get("title")=="磁盘与 inode 使用率":
        for t in p.get("targets",[]):
            e=t.get("expr","").replace("\n"," ")
            print("  ",t.get("refId"),"quote 配对:",e.count(chr(34))%2==0,"|",e[:100])
'
kill %1 2>/dev/null