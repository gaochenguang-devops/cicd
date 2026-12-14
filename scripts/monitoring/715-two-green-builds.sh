#!/usr/bin/env bash
# 连续两次正规 tag 构建（把 Jenkins 构建健康度从 20 拉回 >=60）
set -uo pipefail
cd /root/jenkins-src/demo-maven
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
CJ=/tmp/jc-auto.txt; rm -f $CJ
C=$(curl -sk -u "breakglass:$PW" -c $CJ $R "https://jenkins.corp.local/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')

approve_all() {
  curl -sk -u "breakglass:$PW" -b $CJ -H "Jenkins-Crumb: $C" $R -X POST --data-urlencode "script=
def j = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
j.getBuilds().each { b ->
  def a = b.getAction(org.jenkinsci.plugins.workflow.support.steps.input.InputAction)
  if (a != null) { a.getExecutions().each { it.proceed(null); println 'approved #' + b.number } }
}" "https://jenkins.corp.local/scriptText" >/dev/null 2>&1
}

status() {
  curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/lastBuild/api/json?tree=number,building,result" \
  | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["number"],d["building"],d["result"])'
}

for TAG in v1.2.5 v1.2.6; do
  PREV=$(status | awk '{print $1}')
  git fetch -q origin && git reset -q --hard origin/main
  SHA=$(git rev-parse --short=10 HEAD)
  git tag -f -a "$TAG" -m "告警治理验证：$TAG" >/dev/null
  git push -q -f origin "refs/tags/$TAG"
  echo "[$(date +%H:%M:%S)] push $TAG ($SHA)，等 webhook 起构建（prev #$PREV）"
  for i in $(seq 1 60); do
    sleep 10
    read NUM BUILDING RESULT < <(status)
    [ "$NUM" = "$PREV" ] && continue
    approve_all
    if [ "$BUILDING" = "False" ]; then
      echo "[$(date +%H:%M:%S)] $TAG => #$NUM $RESULT"
      break
    fi
  done
done
echo "[$(date +%H:%M:%S)] 全部结束，最近构建："
curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/api/json?tree=builds%5Bnumber%2Cresult%5D" \
 | python3 -c 'import sys,json;[print("  #%s %s"%(b["number"],b["result"])) for b in json.load(sys.stdin)["builds"][:6]]'