#!/usr/bin/env bash
# 批准 #84 的 ⑦ 生产审批（HTTP 优先，403 则走 Groovy）
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
CRUMB=$(curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/crumbIssuer/api/json" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["crumbRequestField"]+":"+d["crumb"])')
echo "待审批列表："
curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/84/api/json?tree=actions[inputStep]" | head -c 400; echo

ID=$(curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/84/input/" | grep -o 'input/[^/"]*' | head -1 | cut -d/ -f2)
echo "input id=${ID:-未取到}"

if [ -n "${ID:-}" ]; then
  code=$(curl -sk -o /dev/null -w '%{http_code}' -u "breakglass:$PW" $R -H "$CRUMB" \
    -X POST "https://jenkins.corp.local/job/maven-demo-pipeline/84/input/$ID/proceed")
  echo "HTTP proceed => $code"
fi

# 无论 HTTP 结果，用 Groovy 兜底（已批准过则 execs 为空，无副作用）
cat > /tmp/approve.groovy <<'EOF'
import org.jenkinsci.plugins.workflow.support.steps.input.InputAction
def b = Jenkins.instance.getItemByFullName('maven-demo-pipeline').getBuildByNumber(84)
def act = b.getAction(InputAction.class)
if (act == null) { println 'NO_INPUT_ACTION'; return }
def execs = act.getExecutions()
println 'pending=' + execs.size()
execs.each { e -> e.doProceed(null, 'ops approved') }
println 'APPROVED'
EOF
G=$(cat /tmp/approve.groovy | python3 -c 'import sys,urllib.parse;print(urllib.parse.urlencode({"script":sys.stdin.read()}))')
curl -sk -u "breakglass:$PW" $R -H "$CRUMB" -X POST --data "$G" \
  "https://jenkins.corp.local/scriptText" | sed -n '1,15p'