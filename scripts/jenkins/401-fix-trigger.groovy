import com.dabsquared.gitlabjenkins.GitLabPushTrigger
import com.dabsquared.gitlabjenkins.GitLabPushTrigger.BranchFilterType

def name = 'maven-demo-pipeline'
def job = Jenkins.instance.getItemByFullName(name)
if (job == null) { println "NO_JOB ${name}"; return }

println "BEFORE: " + job.getTriggers().keySet().collect { it.class.name }

// 先把已有的 GitLabPushTrigger 摘掉，避免叠加出两份触发
job.getTriggers().keySet().findAll { it instanceof GitLabPushTrigger }.each { job.removeTrigger(it) }

def t = new GitLabPushTrigger()
t.setTriggerOnPush(true)
t.setTriggerOnMergeRequest(false)
t.setTriggerOnNoteRequest(false)
t.setBranchFilterType(BranchFilterType.All)
t.setSecretToken('@@WHT@@')
job.addTrigger(t)
job.save()

println "AFTER : " + job.getTriggers().keySet().collect { it.class.name }
println "SPECS : " + job.getTriggers().keySet().collect { it.toString() }