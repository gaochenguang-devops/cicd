import json,re
p="manifests/monitoring/dashboards/app-red.json"
d=json.load(open(p,encoding="utf-8"))
def walk(ps):
    for x in ps:
        if x.get("panels"): walk(x["panels"])
        for t in (x.get("targets") or []):
            e=t.get("expr") or ""
            if 'traces_service_graph_request_total{server=~"api-gateway' in e:
                t["expr"]=e.replace('server=~"api-gateway.*"','client=~"api-gateway.*",server=~"order-service.*"')
                print("fixed:",t["expr"][:160])
            elif 'traces_service_graph_request_total{failed="true"}' in e and "vector" not in e and "）" not in e:
                if "clamp_min" not in e:
                    t["expr"]=e.rstrip()+" or vector(0)" if "sum by (client, server)" in e else e
                    print("v0:",t["expr"][:140])
walk(d.get("panels",[]))
json.dump(d,open(p,"w",encoding="utf-8"),ensure_ascii=False,indent=1)
