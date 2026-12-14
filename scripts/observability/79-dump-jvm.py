import json
for f in ["app-red","home-overview"]:
    d=json.load(open(f"manifests/monitoring/dashboards/{f}.json",encoding="utf-8"))
    def walk(ps):
        for p in ps:
            if p.get("panels"): walk(p["panels"])
            for t in (p.get("targets") or []):
                e=t.get("expr") or ""
                if "jvm" in e or "restart" in e.lower() or "5xx" in str(p.get("title")):
                    print(f"[{f}] {p.get('title')} :: {e[:220]!r}")
    walk(d.get("panels",[]))
