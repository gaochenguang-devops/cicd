#!/usr/bin/env bash
set -uo pipefail
NEWTOK=corp-gitlab-jenkins-token-2026
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
CJ=/tmp/jc2.txt; rm -f $CJ
C=$(curl -sk -u "breakglass:$PW" -c $CJ $R "https://jenkins.corp.local/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')

SCRIPT="import jenkins.model.Jenkins
def job = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t = job.getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
t.setSecretToken('$NEWTOK')
job.save()
println 'set ok, now=' + t.getSecretToken()"

echo "=== 设置 secretToken ==="
curl -sk -u "breakglass:$PW" -b $CJ -H "Jenkins-Crumb: $C" $R -X POST --data-urlencode "script=$SCRIPT" "https://jenkins.corp.local/scriptText" | head -2

echo "=== GitLab hook 用同一 token ==="
curl -s -X PUT -H "PRIVATE-TOKEN: __GITLAB_PAT__" \
  "http://192.168.200.12/api/v4/projects/4/hooks/3" \
  --data-urlencode "url=https://jenkins.corp.local/project/maven-demo-pipeline" \
  --data-urlencode "token=$NEWTOK" --data-urlencode "tag_push_events=true" \
  -o /dev/null -w "  更新=%{http_code}\n"

echo "=== 触发 ==="
cd /root/jenkins-src/demo-maven
TAG="v1.1.5-$(git rev-parse --short=10 HEAD)"
git tag -f -a "$TAG" -m "验证 token" >/dev/null && git push -q -f origin "refs/tags/$TAG" && echo "  推送 $TAG"
sleep 15
curl -s -H "PRIVATE-TOKEN: __GITLAB_PAT__" "http://192.168.200.12/api/v4/projects/4/hooks/3/events" | python3 -c '
import sys,json
e=json.load(sys.stdin)[0]
print("  投递状态=", e.get("response_status"))'