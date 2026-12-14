#!/bin/bash
# 只允许 tag push 触发构建：branches 只留 refs/tags/*，触发器过滤 NameBasedFilter
set -u
J="http://192.168.200.12:30088"
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
CK=/tmp/jck.txt
TS=$(date +%Y%m%d-%H%M%S)

echo "=== 1. 备份 job 配置 ==="
curl -s -u "$AU" "$J/job/maven-demo-pipeline/config.xml" > "/root/.ci/job-config-before-tagonly-$TS.xml"
echo "saved: /root/.ci/job-config-before-tagonly-$TS.xml ($(stat -c%s /root/.ci/job-config-before-tagonly-$TS.xml) bytes)"

echo "=== 2. 探测当前触发器与分支策略 ==="
CRUMB=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | sed 's/.*"crumb":"\([^"]*\)".*/\1/')
cat > /tmp/probe.groovy <<'GROOVY'
def job = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t = job.getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
println "trigger_class=" + (t ? t.getClass().getName() : 'NONE')
if (t) {
  println "before_type=" + t.getBranchFilterType()
  println "before_name=" + t.getBranchFilterName()
}
def scm = job.getDefinition().getScm()
println "branches_before=" + scm.getBranches().collect { it.getName() }.join(',')
GROOVY
curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" --data-urlencode "script@/tmp/probe.groovy" "$J/scriptText"
echo ""

echo "=== 3. 改为仅 tag 触发 ==="
cat > /tmp/fix.groovy <<'GROOVY'
import com.dabsquared.gitlabjenkins.trigger.filter.BranchFilterType
import hudson.plugins.git.BranchSpec

def job = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t = job.getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
if (t == null) { println "ERR: no GitLabPushTrigger"; return }

// 触发层过滤：只接受 refs/tags/*，main 分支 push 直接不触发（不再产生"找不到分支"的失败构建）
try {
  t.setBranchFilterType(BranchFilterType.NameBasedFilter)
  t.setBranchFilterName('refs/tags/*')
} catch (Throwable e) {
  println "ERR_setFilter=" + e.toString()
}

// SCM 层只保留 tag：双保险，即使触发层漏过也不会去 checkout main
def scm = job.getDefinition().getScm()
scm.setBranches([new BranchSpec('refs/tags/*')])

job.save()
Jenkins.instance.reload()

def job2 = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t2 = job2.getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
println "after_type=" + t2.getBranchFilterType()
println "after_name=" + t2.getBranchFilterName()
println "branches_after=" + job2.getDefinition().getScm().getBranches().collect { it.getName() }.join(',')
GROOVY
curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" --data-urlencode "script@/tmp/fix.groovy" "$J/scriptText"
echo ""

echo "=== 4. 回读 config.xml 确认 ==="
curl -s -u "$AU" "$J/job/maven-demo-pipeline/config.xml" | grep -E "branchFilterType|branchFilterName|<name>refs|<name>\*/main" | sed 's/^ *//'