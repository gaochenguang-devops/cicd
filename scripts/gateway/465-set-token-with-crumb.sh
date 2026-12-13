#!/usr/bin/env bash
set -uo pipefail
NEWTOK=corp-gitlab-jenkins-token-2026
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
CJ=/tmp/jenkins-cookies.txt
rm -f $CJ

echo "=== 取 crumb ==="
C=$(curl -sk -u "breakglass:$PW" -c $CJ $R "https://jenkins.corp.local/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])' 2>/dev/null)
echo "  crumb 长度=${#C}"

SCRIPT="import jenkins.model.Jenkins
def job = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t = job.triggers.find { it.class.simpleName == 'GitLabPushTrigger' }
if (t == null) { println 'NO_TRIGGER' } else { t.setSecretToken('$NEWTOK'); job.save(); println 'OK secretToken set' }"

echo "=== 设置 job secretToken ==="
curl -sk -u "breakglass:$PW" -b $CJ -H "Jenkins-Crumb: $C" $R -X POST \
  --data-urlencode "script=$SCRIPT" "https://jenkins.corp.local/scriptText" | head -3

echo
echo "=== GitLab hook 同步同一 token ==="
curl -s -X PUT -H "PRIVATE-TOKEN: __GITLAB_PAT__" \
  "http://192.168.200.12/api/v4/projects/4/hooks/3" \
  --data-urlencode "url=https://jenkins.corp.local/project/maven-demo-pipeline" \
  --data-urlencode "token=$NEWTOK" --data-urlencode "tag_push_events=true" \
  | python3 -c 'import sys,json;d=json.load(sys.stdin);print("  url=",d.get("url"))'

echo "=== 触发 ==="
cd /root/jenkins-src/demo-maven
TAG="v1.1.4-$(git rev-parse --short=10 HEAD)"
git tag -f -a "$TAG" -m "验证" >/dev/null && git push -q -f origin "refs/tags/$TAG" && echo "  推送 $TAG"
sleep 15
curl -s -H "PRIVATE-TOKEN: __GITLAB_PAT__" "http://192.168.200.12/api/v4/projects/4/hooks/3/events" | python3 -c '
import sys,json
e=json.load(sys.stdin)[0]
print("  投递状态=", e.get("response_status"))'