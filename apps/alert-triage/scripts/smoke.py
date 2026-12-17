"""接口冒烟：反馈闭环、审批门、resolved、重复上报去重。"""
import json
import time
from datetime import datetime, timedelta, timezone

import httpx

c = httpx.Client(base_url="http://127.0.0.1:8095", timeout=60, trust_env=False)
now = datetime.now(timezone.utc)


def alert(status="firing", name="TargetDown", ns="monitoring", inst="10.244.150.77:15020", age=20, extra=None):
    labels = {"alertname": name, "namespace": ns, "instance": inst, "job": "istio-mesh", "severity": "critical", "pod": "prometheus-0"}
    return {
        "status": status,
        "labels": labels,
        "annotations": {"summary": "冒烟测试告警"},
        "startsAt": (now - timedelta(minutes=age)).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "endsAt": (now + timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }


def hook(alerts, status="firing"):
    return {"version": "4", "status": status, "receiver": "triage-local", "groupKey": "smoke",
            "groupLabels": {}, "commonLabels": {}, "commonAnnotations": {}, "alerts": alerts}


print("== 1. 正常告警 ==")
r = c.post("/webhook/alertmanager", json=hook([alert()])).json()
fp = r["results"][0]["fingerprint"]
print(" fp:", fp, "risk:", r["results"][0]["risk"], "notified:", r["results"][0].get("notified"))

print("== 2. 重复上报（应去重、不重复调模型）==")
t = time.time()
r2 = c.post("/webhook/alertmanager", json=hook([alert()])).json()
print(f" {time.time()-t:.1f}s suppressed={r2['results'][0]['suppressed']} noise={r2['results'][0]['noise']}")

print("== 3. resolved ==")
r3 = c.post("/webhook/alertmanager", json=hook([alert(status="resolved")], status="resolved")).json()
d3 = c.get(f"/api/alerts/{fp}").json()
print(" alerted:", r3["results"][0]["alertname"], "| 落库 status:", d3.get("status"), "count:", d3.get("count"), "events:", len(d3.get("events", [])))

print("== 4. 反馈闭环 ==")
fb = c.post("/api/feedback", json={"fingerprint": fp, "correct": False, "expected_risk": "P1", "note": "冒烟：实际应为 P1", "reviewer": "Morning"}).json()
print(" stats:", fb["stats"])
print(" 判错样本:", len(c.get("/api/feedback/samples").json()["items"]))

print("== 5. 高危工具审批门 ==")
resp = c.post("/api/tools/k8s_delete_pod", json={"namespace": "monitoring", "pod": "prometheus-0"})
if resp.status_code == 403:
    print(" 未审批被拒: 403", resp.json().get("detail"))
else:
    print(" BAD: 未拦截 ->", resp.status_code, resp.text[:120])
ap = c.post("/api/approvals", json={"tool": "k8s_delete_pod", "args": {"namespace": "monitoring", "pod": "x"}, "reason": "冒烟"}).json()
print(" 审批单:", ap["approval_id"], "->", c.get(f"/api/approvals/{ap['approval_id']}").json()["tool"])

print("== 6. 汇总 ==")
print(" stats:", json.dumps(c.get("/api/stats").json()["redis"], ensure_ascii=False))
print(" alerts:", len(c.get("/api/alerts?limit=5").json()["items"]))
print(" metrics:\n" + c.get("/metrics").text.strip())
