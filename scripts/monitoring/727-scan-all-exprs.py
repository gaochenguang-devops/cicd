import json, re, subprocess, urllib.parse, urllib.request, base64

cm = json.loads(subprocess.check_output(
    ["kubectl", "-n", "monitoring", "get", "cm", "grafana-dashboards", "-o", "json"]).decode())
data = cm["data"]

BASE = "http://127.0.0.1:8001/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query"
DEFAULTS = {
    "cluster": "corp-single-node", "node": ".*", "instance": ".*", "namespace": ".*",
    "pod": ".*", "container": ".*", "job": ".*", "service": ".*", "deployment": ".*",
    "interval": "5m", "app": ".*", "device": ".*", "mountpoint": ".*", "severity": ".*",
    "__rate_interval": "5m", "__range": "1h", "__interval": "5m",
}

def subst(e):
    e = re.sub(r"\$\{(\w+)(?::[^}]*)?\}", lambda m: DEFAULTS.get(m.group(1), ".*"), e)
    e = re.sub(r"\$(\w+)", lambda m: DEFAULTS.get(m.group(1), ".*"), e)
    return e

def query(e):
    url = BASE + "?query=" + urllib.parse.quote(e)
    try:
        r = json.load(urllib.request.urlopen(url, timeout=8))
    except Exception as ex:
        return "HTTPERR", str(ex)[:80]
    if r.get("status") != "success":
        return r.get("errorType", "err"), (r.get("error") or "")[:120]
    return None, len(r["data"]["result"])

tot = bad = 0
for key, raw in sorted(data.items()):
    try:
        d = json.loads(raw)
    except Exception:
        continue
    if not isinstance(d, dict) or "panels" not in d:
        continue
    title = d.get("title", key)
    found = []
    def walk(o):
        if isinstance(o, dict):
            if "expr" in o and isinstance(o["expr"], str):
                dso = o.get("datasource")
                ds = dso.get("type", "prometheus") if isinstance(dso, dict) else (dso or "prometheus")
                found.append((o.get("refId"), o["expr"], ds))
            for v in o.values():
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)
    walk(d["panels"])
    for ref, expr, ds in found:
        if ds not in ("prometheus", None, ""):
            continue
        if "${ds" in expr or "$ds" in expr:
            pass
        tot += 1
        et, detail = query(subst(expr))
        if et:
            bad += 1
            print("❌ %-22s %s | %s | %s" % (key, ref, et, detail))
            print("     %s" % expr.replace("\n", " ")[:160])
print("---- 共检查 %d 条 Prometheus 查询，语法/执行失败 %d 条" % (tot, bad))