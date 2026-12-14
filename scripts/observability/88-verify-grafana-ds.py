import json,base64,sys,urllib.request
pw=sys.argv[1]
base="http://grafana.monitoring.svc.cluster.local:3000"
def api(p):
    r=urllib.request.Request(base+p,headers={"Authorization":"Basic "+base64.b64encode(f"admin:{pw}".encode()).decode()})
    return json.load(urllib.request.urlopen(r,timeout=20))
dbs=api("/api/search?type=dash-db")
print("看板数:",len(dbs))
tot=0
for d in dbs:
    full=api("/api/dashboards/uid/"+d["uid"])["dashboard"]
    txt=json.dumps(full); ds=set()
    def walk(ps):
        for p in ps:
            if p.get("panels"): walk(p["panels"])
            for o in [p]+ (p.get("targets") or []):
                dsv=o.get("datasource")
                if isinstance(dsv,dict) and dsv.get("uid"): ds.add(dsv["uid"])
    walk(full.get("panels",[]))
    n=0
    def cnt(ps):
        c=0
        for p in ps:
            if p.get("type")!="row": c+=1
            if p.get("panels"): c+=cnt(p["panels"])
        return c
    n=cnt(full.get("panels",[]))
    tot+=n
    print(f"  {d['title'][:36]:38} panels={n:3} ds={sorted(ds)} prom-main={'YES' if 'prom-main' in txt else 'no'}")
print("面板总数:",tot)
