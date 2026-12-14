#!/usr/bin/env bash
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
echo "=== lastBuild ==="
curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/lastBuild/api/json?tree=number,result,building,timestamp" ; echo
echo "=== 构建列表（前 5）==="
curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/api/json?tree=builds%5Bnumber%2Cresult%5D" | python3 -c '
import sys,json
d=json.load(sys.stdin)
for b in d["builds"][:6]: print("  #%s %s"%(b["number"],b["result"]))'
echo
echo "=== 指标 ordinal ==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query?query=default_jenkins_builds_last_build_result_ordinal" \
 | python3 -c '
import sys,json
for r in json.load(sys.stdin)["data"]["result"]:
    print("  ",r["metric"].get("jenkins_job"),"=",r["value"][1])'
echo
echo "=== bridge 用 python 自测 ==="
kubectl -n monitoring exec deploy/dingtalk-bridge -- python3 -c '
import json,urllib.request
body=json.dumps({"version":"4","status":"firing","alerts":[{"status":"firing","labels":{"alertname":"OPS-TEST","severity":"info"},"annotations":{"summary":"链路自检"},"startsAt":"2026-12-12T12:40:00Z"}]}).encode()
req=urllib.request.Request("http://127.0.0.1:8080/webhook",data=body,headers={"Content-Type":"application/json"})
try:
    r=urllib.request.urlopen(req,timeout=10); print("  bridge=",r.status, r.read()[:200])
except Exception as e: print("  bridge ex:",e)' 2>&1 | tail -3
sleep 2
kubectl -n monitoring logs deploy/dingtalk-bridge --tail=10