import com.dabsquared.gitlabjenkins.GitLabPushTrigger
import com.dabsquared.gitlabjenkins.trigger.filter.BranchFilterType

def job = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t = job.getTriggers().values().find { it instanceof GitLabPushTrigger }
if (t == null) { println 'NO_TRIGGER'; return }

t.setBranchFilterType(BranchFilterType.All)
job.save()
println "bft_after=" + t.getBranchFilterType()
println "triggers=" + job.getTriggers().values().collect { it.class.name }
println "token_set=" + (t.getSecretToken() != null && t.getSecretToken().toString() != '')

// 顺手确认扫描凭据是否被 JCasC 加载
def ids = com.cloudbees.plugins.credentials.CredentialsProvider.lookupCredentials(
    com.cloudbees.plugins.credentials.common.StandardUsernamePasswordCredentials.class,
    Jenkins.instance, null, null
).collect { it.id }
println "harbor-scan-reader=" + ids.contains('harbor-scan-reader')
println "harbor-jenkins-ci=" + ids.contains('harbor-jenkins-ci')
println "gitlab-pat=" + ids.contains('gitlab-pat')