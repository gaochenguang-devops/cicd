import json, subprocess
cm = json.loads(subprocess.check_output(["kubectl","-n","monitoring","get","cm","grafana-dashboards","-o","json"]).decode())
raw = cm["data"]["13332-kube-state-metrics-v2.json"]
print("len:", len(raw))
i = 0
while True:
    i = raw.find("}{", i)
    if i < 0:
        break
    print("...", repr(raw[max(0,i-90):i+12]))
    i += 2