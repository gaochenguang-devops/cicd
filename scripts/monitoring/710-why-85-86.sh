#!/usr/bin/env bash
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
for n in 85 86; do
  echo "===== #$n 触发信息 ====="
  curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/$n/api/json?tree=actions%5Bcauses%5BshortDescription%5D%5D,description" | head -c 600; echo
  echo "===== #$n 失败关键行 ====="
  curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/$n/consoleText" \
   | grep -nE "ERROR|FAIL|error:|Finished:|stage \(|Exception" | tail -18
  echo
done