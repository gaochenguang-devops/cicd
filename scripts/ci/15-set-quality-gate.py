#!/usr/bin/env python3
"""建立 MR 门禁用的质量门禁（整体指标，CE 首扫也能判定），并绑定到 demo-maven"""
import json
import urllib.parse
import urllib.request

HOST = "http://10.96.49.186:9000"
TOKEN = "__SONAR_CI_TOKEN__"
GATE = "mr-gate"
PROJECT = "com.corp:maven-demo"

CONDITIONS = [
    ("coverage", "LT", "70"),   # 整体覆盖率低于 70% 不过
    ("bugs", "GT", "0"),        # 有 bug 就不过
    ("vulnerabilities", "GT", "0"),
    ("code_smells", "GT", "30"),
]


def call(path, data=None, method=None):
    url = HOST + path
    body = urllib.parse.urlencode(data).encode() if data else None
    req = urllib.request.Request(url, data=body, method=method or ("POST" if data else "GET"),
                                 headers={"Authorization": "Bearer " + TOKEN})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw.strip().startswith(b"{") else raw.decode())
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:200]


print("create gate:", call("/api/qualitygates/create", {"name": GATE}))
for metric, op, err in CONDITIONS:
    print(f"  cond {metric} {op} {err}:", call("/api/qualitygates/create_condition",
                                              {"gateName": GATE, "metric": metric, "op": op, "error": err}))
print("select:", call("/api/qualitygates/select", {"projectKey": PROJECT, "gateName": GATE}))
code, st = call(f"/api/qualitygates/project_status?projectKey={PROJECT}")
print("status:", json.dumps(st)[:600])
code, show = call(f"/api/qualitygates/show?name={GATE}")
print("gate conditions:", [(c["metric"], c["op"], c["error"], c.get("status")) for c in show.get("conditions", [])])