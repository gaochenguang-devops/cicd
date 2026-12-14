import json
for f in ["otel-service-map","app-red"]:
    d=json.load(open(f"manifests/monitoring/dashboards/{f}.json",encoding="utf-8"))
    def walk(ps):
        for p in ps:
            if p.get("panels"): walk(p["panels"])
            for t in (p.get("targets") or []):
                e=t.get("expr") or ""
                if "service_graph" in e: print(f"[{f}] {p.get('title')} :: {e!r}")
    walk(d.get("panels",[]))
