#!/usr/bin/env bash
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
API="https://jenkins.corp.local/job/maven-demo-pipeline"
R="--resolve jenkins.corp.local:443:192.168.200.210"

echo "=== 等 20s 看 webhook 有没有触发 ==="
sleep 20
curl -sk -u "breakglass:$PW" $R "$API/api/json?tree=builds%5Bnumber,building,result%5D" | head -c 200; echo

echo
echo "=== 手动触发一次（不指定 tag，走 main 快照路径，不会部署生产）==="
curl -sk -u "breakglass:$PW" $R -X POST "$API/buildWithParameters?ENVIRONMENT=dev&DEPLOY=false&SKIP_SONAR=false&BUILD_RELEASE=false" -o /dev/null -w "  触发HTTP=%{http_code}\n"
sleep 12
curl -sk -u "breakglass:$PW" $R "$API/api/json?tree=builds%5Bnumber,building,result%5D" | head -c 200; echo