#!/usr/bin/env bash
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
API="https://jenkins.corp.local/job/maven-demo-pipeline"
for i in $(seq 1 20); do
  sleep 15
  J=$(curl -sk -u "breakglass:$PW" $R "$API/lastBuild/api/json?tree=number,building,result" 2>/dev/null)
  N=$(echo "$J" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["number"],d["building"],d["result"])' 2>/dev/null)
  S=$(curl -sk -u "breakglass:$PW" $R "$API/lastBuild/consoleText" 2>/dev/null | grep -oE "^\[Pipeline\] stage|阶段|①.*|②.*|③.*|④.*|⑤.*|⑥.*|⑦.*|⑧.*|⑨.*|⑩.*|审批|等待" | tail -3)
  echo "[$i] $N | $(echo "$S" | tr '\n' ' ')"
  case "$N" in *True*) ;; *) echo "  构建已结束"; break;; esac
done
echo
echo "=== 最后 40 行日志 ==="
curl -sk -u "breakglass:$PW" $R "$API/lastBuild/consoleText" | tail -40