#!/usr/bin/env bash
set -uo pipefail
NEWTOK=corp-gitlab-jenkins-token-2026
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"

echo "=== 用 Groovy 把 job 的 secretToken 设为明文已知值 ==="
SCRIPT="import jenkins.model.Jenkins
def job = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t = job.triggers.find { it.class.simpleName == 'GitLabPushTrigger' }
if (t == null) { println 'NO_TRIGGER'; return }
t.setSecretToken('$NEWTOK')
job.save()
println 'OK: ' + (t.getSecretToken() != null)"
curl -sk -u "breakglass:$PW" $R -X POST --data-urlencode "script=$SCRIPT" "https://jenkins.corp.local/scriptText"

echo
echo "=== 同步到 GitLab hook ==="
curl -s -X PUT -H "PRIVATE-TOKEN: __GITLAB_PAT__" \
  "http://192.168.200.12/api/v4/projects/4/hooks/3" \
  --data-urlencode "url=https://jenkins.corp.local/project/maven-demo-pipeline" \
  --data-urlencode "token=$NEWTOK" \
  --data-urlencode "tag_push_events=true" \
  | python3 -c 'import sys,json;d=json.load(sys.stdin);print("  url=",d.get("url"),"tag_push=",d.get("tag_push_events"))'

echo "=== 重新打 tag ==="
cd /root/jenkins-src/demo-maven
SHA=$(git rev-parse --short=10 HEAD)
TAG="v1.1.3-${SHA}"
git tag -f -a "$TAG" -m "验证 hook token 重设" >/dev/null
git push -q -f origin "refs/tags/$TAG" && echo "  已推送 $TAG"
sleep 15
curl -s -H "PRIVATE-TOKEN: __GITLAB_PAT__" "http://192.168.200.12/api/v4/projects/4/hooks/3/events" | python3 -c '
import sys,json
e=json.load(sys.stdin)[0]
print("  投递:", e.get("created_at"), "状态=", e.get("response_status"))'