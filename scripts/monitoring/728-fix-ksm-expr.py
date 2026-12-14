import json, subprocess

CM = ["kubectl", "-n", "monitoring", "get", "cm", "grafana-dashboards", "-o", "json"]
KEY = "13332-kube-state-metrics-v2.json"

cm = json.loads(subprocess.check_output(CM).decode())
raw = cm["data"][KEY]
d = json.loads(raw)

fixed = []

def walk(o):
    if isinstance(o, dict):
        e = o.get("expr")
        if isinstance(e, str) and "}{" in e:
            new = e
            new = new.replace('{resource="cpu"}{namespace=', '{resource="cpu",namespace=')
            new = new.replace('{resource="memory"}{namespace=', '{resource="memory",namespace=')
            new = new.replace('"$namespace" ,cluster=', '"$namespace",cluster=')
            if new != e:
                o["expr"] = new
                fixed.append(new)
        for v in o.values():
            walk(v)
    elif isinstance(o, list):
        for v in o:
            walk(v)

walk(d)
print("  修复表达式数:", len(fixed))
for f in fixed:
    print("   ->", f)
if not fixed:
    raise SystemExit(0)

d["version"] = int(d.get("version", 1)) + 1
raw2 = json.dumps(d, ensure_ascii=False, indent=2)
patch = {"data": {KEY: raw2}}
open("/tmp/ksm-patch.json", "w", encoding="utf-8").write(json.dumps(patch, ensure_ascii=False))
subprocess.check_call(["kubectl", "patch", "cm", "grafana-dashboards", "-n", "monitoring",
                       "--type", "merge", "--patch-file", "/tmp/ksm-patch.json"])
cm2 = json.loads(subprocess.check_output(CM).decode())
print("  key 数:", len(cm2["data"]), "| version:", json.loads(cm2["data"][KEY])["version"])