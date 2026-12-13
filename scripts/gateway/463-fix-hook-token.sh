#!/usr/bin/env bash
set -uo pipefail
echo "=== Jenkins 侧该 job 的 CI token ==="
TK=$(kubectl -n jenkins exec deploy/jenkins -c jenkins -- bash -c "grep -o '<secretToken>[^<]*</secretToken>' /var/jenkins_home/jobs/maven-demo-pipeline/config.xml | head -1" 2>/dev/null | sed 's/<[^>]*>//g')
if [ -z "${TK:-}" ]; then
  echo "  config.xml 里没有 secretToken，尝试 JCasC/环境变量"
  TK=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.JENKINS_CI_TOKEN}' 2>/dev/null | base64 -d)
fi
if [ -z "${TK:-}" ]; then echo "  找不到 token，停止"; exit 2; fi
echo "  token 长度=${#TK}"

TOK=__GITLAB_PAT__
echo "=== 写回 GitLab hook（带 token）==="
curl -s -X PUT -H "PRIVATE-TOKEN: $TOK" \
  "http://192.168.200.12/api/v4/projects/4/hooks/3" \
  --data-urlencode "url=https://jenkins.corp.local/project/maven-demo-pipeline" \
  --data-urlencode "token=$TK" \
  | python3 -c 'import sys,json;d=json.load(sys.stdin);print("  url=",d.get("url"),"tag_push=",d.get("tag_push_events"),"token字段返回=",repr(d.get("token"))[:12])'

echo "=== 重新投递（重建同名 tag）==="
cd /root/jenkins-src/demo-maven
SHA=$(git rev-parse --short=10 HEAD)
TAG="v1.1.2-${SHA}"
git tag -f -a "$TAG" -m "验证 hook token 修复" >/dev/null
git push -q -f origin "refs/tags/$TAG" && echo "  已推送 $TAG"
sleep 12
curl -s -H "PRIVATE-TOKEN: $TOK" "http://192.168.200.12/api/v4/projects/4/hooks/3/events" | python3 -c '
import sys,json
e=json.load(sys.stdin)[0]
print("  投递:", e.get("created_at"), "状态=", e.get("response_status"))
'