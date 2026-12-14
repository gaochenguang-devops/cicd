import com.dabsquared.gitlabjenkins.GitLabPushTrigger

def job = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t = job.getTriggers().values().find { it instanceof GitLabPushTrigger }
println "hasTrigger=" + (t != null)
if (t != null) {
    println "bft_before=" + t.getBranchFilterType()
    try {
        t.setBranchFilterType('All')
        println "set to All ok"
    } catch (Throwable e) {
        println "setBranchFilterType failed: " + e.class.name + " / " + e.message
    }
    job.save()
    println "bft_after=" + t.getBranchFilterType()
}
println "triggers=" + job.getTriggers().values().collect { it.class.name }
println "token_set=" + (t != null && t.getSecretToken() != null && t.getSecretToken().getPlainText() != '')