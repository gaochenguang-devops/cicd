#!/usr/bin/env bash
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
echo "=== maven-demo-pipeline 最近 5 次构建 ==="
curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/api/json?tree=builds[number,result,timestamp]&range=0,5" \
 | python3 -c 'import sys,json,datetime;[print("  #%s %s %s"%(b["number"],b["result"],datetime.datetime.fromtimestamp(b["timestamp"]/1000))) for b in json.load(sys.stdin)["builds"]]'
echo
echo "=== Jenkins 全部 job ==="
curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/api/json?tree=jobs[name,color]" \
 | python3 -c 'import sys,json;[print("  ",j["name"],j["color"]) for j in json.load(sys.stdin)["jobs"]]'
echo
echo "=== 是否存在 aiops 相关负载 ==="
kubectl get pods -A 2>/dev/null | grep -i "aiops\|ai-gw" || echo "  无"
echo
echo "=== 指标完整标签（maven-demo-pipeline）==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query?query=default_jenkins_builds_last_build_result%7Bjenkins_job%3D%22maven-demo-pipeline%22%7D" | python3 -c '
import sys,json
d=json.load(sys.stdin)
for r in d["data"]["result"]: print("  labels=",r["metric"],"value=",r["value"][1])'
echo
echo "=== 给 dingtalk-bridge 发一条测试告警 ==="
curl -s -m 10 -X POST -H 'Content-Type: application/json' \
 -d '{"version":"4","status":"firing","alerts":[{"status":"firing","labels":{"alertname":"OPS-TEST","severity":"info"},"annotations":{"summary":"链路自检：忽略此条"},"startsAt":"2026-12-12T12:40:00Z"}]}' \
 http://dingtalk-bridge.monitoring.svc.cluster.local:8080/webhook -o /dev/null -w "  bridge HTTP=%{http_code}\n" 2>&1 || echo "  bridge 不可达"
sleep 2
kubectl -n monitoring logs deploy/dingtalk-bridge --tail=6