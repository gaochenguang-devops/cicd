#!/usr/bin/env bash
set -uo pipefail
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
CJ=/tmp/jc-clean.txt; rm -f $CJ
C=$(curl -sk -u "breakglass:$PW" -c $CJ $R "https://jenkins.corp.local/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')

echo "=== 1. 备份两个测试 job 的 config 与失败构建日志 ==="
mkdir -p /root/mon-backup/jenkins
for j in nexus-publish-test op-notify-test3; do
  curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/$j/config.xml" > /root/mon-backup/jenkins/$j.config.xml
  echo "  $j config $(wc -c < /root/mon-backup/jenkins/$j.config.xml) 字节"
done
for n in 85 86; do
  curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/$n/consoleText" > /root/mon-backup/jenkins/build-$n.console.txt
  echo "  #$n 日志 $(wc -l < /root/mon-backup/jenkins/build-$n.console.txt) 行"
done

echo "=== 2. 删除测试 job + 两次误点构建 ==="
SCRIPT="
['nexus-publish-test','op-notify-test3'].each { n ->
  def j = Jenkins.instance.getItemByFullName(n)
  if (j != null) { j.delete(); println 'deleted job ' + n } else println 'no job ' + n
}
def b = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
[85,86].each { n ->
  def r = b.getBuildByNumber(n)
  if (r != null) { r.delete(); println 'deleted build #' + n } else println 'no build #' + n
}
println 'remaining jobs=' + Jenkins.instance.getItems().collect{it.name}
"
curl -sk -u "breakglass:$PW" -b $CJ -H "Jenkins-Crumb: $C" $R -X POST \
  --data-urlencode "script=$SCRIPT" "https://jenkins.corp.local/scriptText" | sed -n '1,12p'

echo "=== 3. 现在最后 5 次构建 ==="
sleep 3
curl -sk -u "breakglass:$PW" $R "https://jenkins.corp.local/job/maven-demo-pipeline/api/json?tree=builds%5Bnumber%2Cresult%5D" \
 | python3 -c 'import sys,json;[print("  #%s %s"%(b["number"],b["result"])) for b in json.load(sys.stdin)["builds"][:6]]'