import com.dabsquared.gitlabjenkins.GitLabPushTrigger

def name = 'maven-demo-pipeline'
def job = Jenkins.instance.getItemByFullName(name)
if (job == null) { println "NO_JOB ${name}"; return }

println "BEFORE: " + job.getTriggers().keySet().collect { it.class.name }
job.getTriggers().keySet().findAll { it instanceof GitLabPushTrigger }.each { job.removeTrigger(it) }

def t = new GitLabPushTrigger()
t.setTriggerOnPush(true)
t.setTriggerOnMergeRequest(false)
t.setTriggerOnNoteRequest(false)
t.setSecretToken('@@WHT@@')
println "DEFAULT branchFilterType = " + t.getBranchFilterType()
job.addTrigger(t)
job.save()

println "AFTER : " + job.getTriggers().keySet().collect { it.class.name }
println "BFT   : " + job.getTriggers().keySet().collect { it.getBranchFilterType() }