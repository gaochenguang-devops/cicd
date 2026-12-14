import json,base64,sys,urllib.request
pw=sys.argv[1]; base="http://grafana.monitoring.svc.cluster.local:3000"
def api(p,data=None):
    h={"Authorization":"Basic "+base64.b64encode(f"admin:{pw}".encode()).decode()}
    if data: h["Content-Type"]="application/json"
    r=urllib.request.Request(base+p,headers=h,data=json.dumps(data).encode() if data else None)
    return json.load(urllib.request.urlopen(r,timeout=30))
for d in api("/api/datasources"): print(f"DS {d['name']:14} uid={d['uid']:12} type={d['type']:14} default={d['isDefault']}")
# 抽样：默认数据源渲染 3 个表达式
q=[("node-exporter CPU","100*(1-avg(rate(node_cpu_seconds_total{mode=\"idle\"}[5m])))"),
   ("probe_success","probe_success"),
   ("kube pod 数","count(kube_pod_info)")]
for name,e in q:
    r=api("/api/ds/query",{"queries":[{"refId":"A","expr":e,"datasource":{"type":"prometheus","uid":"thanos-main"},"instant":True}],"from":"now-5m","to":"now"})
    fr=r.get("results",{}).get("A",{}).get("frames",[])
    val=None
    if fr:
        try: val=fr[0]["data"]["values"][1][0]
        except Exception: val="?"
    print(f"  {name:20} frames={len(fr)} value={val}")
