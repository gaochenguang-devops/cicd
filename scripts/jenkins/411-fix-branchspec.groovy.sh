#!/bin/bash
# 用 Groovy 反射改 GitSCM.branches（setBranches 不存在），并验证触发器过滤是否持久化
set -u
J="http://192.168.200.12:30088"
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
CK=/tmp/jck2.txt

CRUMB=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | sed 's/.*"crumb":"\([^"]*\)".*/\1/')

cat > /tmp/fix2.groovy <<'GROOVY'
import hudson.plugins.git.BranchSpec
import com.dabsquared.gitlabjenkins.trigger.filter.BranchFilterType

def dump = { String tag ->
  def j = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
  def t = j.getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
  println tag + " filter_type=" + (t ? t.getBranchFilterType() : 'NONE') + " filter_name=" + (t ? t.getBranchFilterName() : '-')
  println tag + " branches=" + j.getDefinition().getScm().getBranches().collect { it.getName() }.join('|')
}

dump('BEFORE')

def job = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def scm = job.getDefinition().getScm()
try {
  def f = scm.getClass().getDeclaredField('branches')
  f.setAccessible(true)
  f.set(scm, [new BranchSpec('refs/tags/*')])
  println "reflect_set=OK"
} catch (Throwable e) {
  println "reflect_set=ERR " + e.toString()
}

def t = job.getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
try {
  t.setBranchFilterType(BranchFilterType.NameBasedFilter)
  t.setBranchFilterName('refs/tags/*')
  println "filter_set=OK"
} catch (Throwable e) {
  println "filter_set=ERR " + e.toString()
}

job.save()
Jenkins.instance.reload()

dump('AFTER')
GROOVY

curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" --data-urlencode "script@/tmp/fix2.groovy" "$J/scriptText"
echo ""
echo "=== config.xml 关键行 ==="
curl -s -u "$AU" "$J/job/maven-demo-pipeline/config.xml" | grep -E "branchFilter|<name>(refs|\*/)" | sed 's/^ *//'