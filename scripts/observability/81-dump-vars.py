import json
d=json.load(open("manifests/monitoring/dashboards/app-red.json",encoding="utf-8"))
for v in d.get("templating",{}).get("list",[]):
    print("VAR",v.get("name"),"|type",v.get("type"),"|query",str(v.get("query"))[:120],"|current",json.dumps(v.get("current"),ensure_ascii=False)[:120])
