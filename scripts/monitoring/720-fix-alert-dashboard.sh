#!/usr/bin/env bash
# 修告警看板的两个显示缺陷：无告警时 stat 面板残留旧值、明细表提示不明确
set -uo pipefail
B=/root/mon-backup; mkdir -p $B
kubectl -n monitoring get cm grafana-dashboards -o yaml > $B/grafana-dashboards.$(date +%H%M%S).yaml

kubectl -n monitoring get cm grafana-dashboards -o jsonpath='{.data.alerting-overview\.json}' > /tmp/ao.json
python3 - <<'EOF'
import json
p='/tmp/ao.json'
j=json.load(open(p))
changed=[]
for panel in j.get("panels",[]):
    t=panel.get("title","")
    for tg in panel.get("targets",[]):
        e=tg.get("expr","")
        # 关键修复：空向量会让 range 查询的 Last 一直停在“最后一次有值”的那一刻，
        # 于是告警已恢复、面板还挂着 1。加 or vector(0) 让“0 条”成为真实数据点。
        if e.strip() in ('sum(ALERTS{alertstate="firing"})',
                         'sum(ALERTS{alertstate="firing",severity="critical"})',
                         'sum(ALERTS{alertstate="firing",severity="warning"})'):
            tg["expr"]="(" + e + ") or vector(0)"
            changed.append((t,tg["expr"]))
        # stat 面板显式把“无数据”显示成 0
        if panel.get("type")=="stat":
            panel.setdefault("fieldConfig",{}).setdefault("defaults",{})["noValue"]="0"
        if t=="告警明细":
            tg["instant"]=True          # 明细必须是“此刻”的，不要画区间
            panel.setdefault("fieldConfig",{}).setdefault("defaults",{})["noValue"]="当前无告警 ✅"
    if t=="告警明细":
        panel.setdefault("options",{})["showHeader"]=True
j["version"]=int(j.get("version",1))+1
json.dump(j,open(p,'w'),ensure_ascii=False,indent=2)
for c in changed: print("  改写:",c[0],"→",c[1])
print("  dashboard version →",j["version"])
EOF

kubectl -n monitoring create cm grafana-dashboards \
  --from-file=alerting-overview.json=/tmp/ao.json \
  --dry-run=client -o yaml > /tmp/cm-new.yaml
echo "  ⚠ 仅替换单文件会丢其他 12 个 key，改用 patch 方式"
python3 - <<'EOF'
import json,subprocess
cur=json.loads(subprocess.check_output(["kubectl","-n","monitoring","get","cm","grafana-dashboards","-o","json"]))["data"]
cur["alerting-overview.json"]=open('/tmp/ao.json').read()
open('/tmp/cm-all.json','w').write(json.dumps({"data":cur},ensure_ascii=False))
print("  key 数:",len(cur))
EOF
kubectl -n monitoring patch cm grafana-dashboards --type merge --patch-file /tmp/cm-all.json
echo "  等 Grafana 侧 dashboard provider 重新加载（约 15s）"
sleep 15
GPW=$(kubectl -n monitoring get secret grafana -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d)
USR=$(kubectl -n monitoring get secret grafana -o jsonpath='{.data.admin-user}' 2>/dev/null | base64 -d)
echo "  grafana 用户=${USR:-未取到}"
echo "=== 校验 Grafana 里生效的面板表达式 ==="
kubectl -n monitoring port-forward svc/grafana 13000:3000 >/tmp/pf.log 2>&1 &
sleep 4
curl -s -u "${USR:-admin}:${GPW}" "http://127.0.0.1:13000/api/search?query=%E5%91%8A%E8%AD%A6" | head -c 400; echo
curl -s -u "${USR:-admin}:${GPW}" "http://127.0.0.1:13000/api/dashboards/uid/alerting-overview" \
 | python3 -c '
import sys,json
d=json.load(sys.stdin)
if "dashboard" not in d: print("  ",str(d)[:200]); raise SystemExit
for p in d["dashboard"]["panels"]:
    if p.get("title") in ("Firing 总数","Critical","Warning","告警明细"):
        print("  ",p["title"],"→",[t.get("expr") for t in p.get("targets",[])],"instant=",[t.get("instant") for t in p.get("targets",[])])
'
kill %1 2>/dev/null