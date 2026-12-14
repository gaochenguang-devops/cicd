#!/bin/bash
# 用 script console 关 lightweight（REST 覆盖 config.xml 返回 500，怀疑 definition 段有校验）
set -u
J="http://192.168.200.12:30088"
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
CK=/tmp/jck7.txt
CRUMB=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | sed 's/.*"crumb":"\([^"]*\)".*/\1/')

cat > /tmp/fixlw.groovy <<'GROOVY'
def job = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def d = job.getDefinition()
println "class=" + d.getClass().getName()
println "before_lightweight=" + d.isLightweight()
try {
  d.setLightweight(false)
  job.save()
  println "set=OK"
} catch (Throwable e) {
  println "set=ERR " + e.toString()
}
Jenkins.instance.reload()
def d2 = Jenkins.instance.getItemByFullName('maven-demo-pipeline').getDefinition()
println "after_lightweight=" + d2.isLightweight()
println "branches=" + d2.getScm().getBranches().collect { it.getName() }.join('|')
GROOVY

curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" --data-urlencode "script@/tmp/fixlw.groovy" "$J/scriptText"
echo ""
echo "=== config.xml ==="
curl -s -u "$AU" "$J/job/maven-demo-pipeline/config.xml" | grep -o '<lightweight>[a-z]*</lightweight>'