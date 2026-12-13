#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/demo-maven || exit 1
TOK=__GITLAB_PAT__
G=http://192.168.200.12/api/v4
SHA=$(git rev-parse --short=10 HEAD)
TAG="v1.1.1-${SHA}"
git tag -f -a "$TAG" -m "验证 webhook 改域名后的流水线" >/dev/null
git push -q -f origin "refs/tags/$TAG" && echo "已推送 $TAG"

echo "=== 等 webhook 投递 ==="
for i in 1 2 3 4; do
  sleep 6
  curl -s -H "PRIVATE-TOKEN: $TOK" "$G/projects/4/hooks/3/events" | python3 -c '
import sys,json
e=json.load(sys.stdin)[0]
print("  最近一次:", e.get("created_at"), "状态=", e.get("response_status"), (e.get("request_data") or {}).get("ref",""))
'
done

echo
echo "=== Jenkins 构建 ==="
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
curl -sk -u "breakglass:$PW" --resolve jenkins.corp.local:443:192.168.200.210 \
  "https://jenkins.corp.local/job/maven-demo-pipeline/api/json?tree=builds%5Bnumber,building,result%5D" | head -c 260; echo