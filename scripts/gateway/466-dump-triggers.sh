#!/usr/bin/env bash
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
CJ=/tmp/jc.txt; rm -f $CJ
C=$(curl -sk -u "breakglass:$PW" -c $CJ $R "https://jenkins.corp.local/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')

SCRIPT='import jenkins.model.Jenkins
def job = Jenkins.instance.getItemByFullName("maven-demo-pipeline")
println "job class: " + job.getClass().getName()
def ts = job.getTriggers()
println "trigger count: " + ts.size()
ts.each { k, v -> println "  key=" + k.getClass().getName() + " value=" + v.getClass().getName() }'

curl -sk -u "breakglass:$PW" -b $CJ -H "Jenkins-Crumb: $C" $R -X POST \
  --data-urlencode "script=$SCRIPT" "https://jenkins.corp.local/scriptText"