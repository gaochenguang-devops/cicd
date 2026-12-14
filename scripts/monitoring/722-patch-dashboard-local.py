import json, io

p = r"C:\Users\morning\Desktop\cicd\manifests\monitoring\dashboards\alerting-overview.json"
j = json.load(io.open(p, encoding="utf-8"))
changed = []
for panel in j.get("panels", []):
    t = panel.get("title", "")
    for tg in panel.get("targets", []):
        e = tg.get("expr", "")
        if e.strip() in ('sum(ALERTS{alertstate="firing"})',
                         'sum(ALERTS{alertstate="firing",severity="critical"})',
                         'sum(ALERTS{alertstate="firing",severity="warning"})'):
            tg["expr"] = "(" + e + ") or vector(0)"
            changed.append(t)
        if panel.get("type") == "stat":
            panel.setdefault("fieldConfig", {}).setdefault("defaults", {})["noValue"] = "0"
        if t == "告警明细":
            tg["instant"] = True
            panel.setdefault("fieldConfig", {}).setdefault("defaults", {})["noValue"] = "当前无告警 ✅"
j["version"] = 2
io.open(p, "w", encoding="utf-8").write(json.dumps(j, ensure_ascii=False, indent=2))
print("changed:", changed)