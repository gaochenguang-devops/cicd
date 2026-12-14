#!/bin/bash
# 摸清 GitLabPushTrigger 的真实字段名，并强制把 refs/tags/* 写进去（含 spec 兜底）
set -u
J="http://192.168.200.12:30088"
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
CK=/tmp/jck3.txt
CRUMB=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | sed 's/.*"crumb":"\([^"]*\)".*/\1/')

cat > /tmp/fix3.groovy <<'GROOVY'
def j = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t = j.getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
println "=== declared fields ==="
t.getClass().getDeclaredFields().each { f ->
  try { f.setAccessible(true); println "  " + f.name + " (" + f.type.simpleName + ") = " + f.get(t) }
  catch (Throwable e) { println "  " + f.name + " (err)" }
}
println "getter_name=[" + t.getBranchFilterName() + "] getter_type=" + t.getBranchFilterType()

def setName = { String n ->
  ['branchFilterName', 'branchFilterRegex'].each { fn ->
    try {
      def f = t.getClass().getDeclaredField(fn)
      f.setAccessible(true)
      f.set(t, n)
      println "  set " + fn + " -> " + n
    } catch (Throwable e) { }
  }
}
setName('refs/tags/*')
try { t.setSpec('refs/tags/*'); println "  set spec" } catch (Throwable e) { println "  spec_err " + e.toString() }
j.save()
Jenkins.instance.reload()

def t2 = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
    .getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
println "AFTER name=[" + t2.getBranchFilterName() + "] type=" + t2.getBranchFilterType() + " spec=[" + t2.getSpec() + "]"
GROOVY

curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" --data-urlencode "script@/tmp/fix3.groovy" "$J/scriptText"
echo ""
echo "=== config.xml ==="
curl -s -u "$AU" "$J/job/maven-demo-pipeline/config.xml" | sed -n "/GitLabPushTrigger/,/setBuildDescription/p" | sed 's/^ *//'