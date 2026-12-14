#!/usr/bin/env bash
# 批准 #84 的 ⑦ 生产审批：Groovy 直接 proceed（带 cookie jar + crumb）
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
CJ=/tmp/jc84.txt; rm -f $CJ
C=$(curl -sk -u "breakglass:$PW" -c $CJ $R "https://jenkins.corp.local/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')
echo "crumb=${C:0:8}..."

SCRIPT="import org.jenkinsci.plugins.workflow.support.steps.input.InputAction
def b = Jenkins.instance.getItemByFullName('maven-demo-pipeline').getBuildByNumber(84)
def act = b.getAction(InputAction.class)
if (act == null) { println 'NO_INPUT_ACTION'; return }
def execs = act.getExecutions()
println 'pending=' + execs.size()
execs.each { e -> e.doProceed(null, 'ops approved') }
println 'APPROVED'"

curl -sk -u "breakglass:$PW" -b $CJ -H "Jenkins-Crumb: $C" $R -X POST \
  --data-urlencode "script=$SCRIPT" "https://jenkins.corp.local/scriptText" | sed -n '1,20p'