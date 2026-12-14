import json,base64,sys,urllib.request
pw=sys.argv[1]
base="http://grafana.monitoring.svc.cluster.local:3000"
def api(p):
    r=urllib.request.Request(base+p,headers={"Authorization":"Basic "+base64.b64encode(f"admin:{pw}".encode()).decode()})
    return json.load(urllib.request.urlopen(r,timeout=20))
for d in api("/api/search?type=dash-db"):
    full=api("/api/dashboards/uid/"+d["uid"])["dashboard"]
    vs=full.get("templating",{}).get("list",[])
    bad=[]
    for v in vs:
        if v.get("type") in ("datasource","constant","custom"):
            cur=v.get("current") or {}
            val=cur.get("value") if isinstance(cur,dict) else cur
            bad.append(f"{v['name']}={val}")
    if bad: print(f"{d['title'][:34]:36} " + " | ".join(bad))
