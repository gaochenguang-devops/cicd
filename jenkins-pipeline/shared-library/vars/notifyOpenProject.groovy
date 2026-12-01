// notifyOpenProject.groovy —— 把流水线结果回写到 OpenProject 工单
//
// 背景：OpenProject 社区版没有 Jenkins 插件，也没有 GitLab 原生仓库集成（企业版功能），
// 但 API v3 是免费的。所以走「Jenkins → API v3 评论」这条路：
//   - 工单号来源：提交信息里的 OP#<id>（推荐），或显式传 wpIds
//   - 评论内容：构建结果、分支/提交、镜像、流水线链接、GitLab 提交链接
//
// 为什么用 curl 而不是 httpRequest 步骤：本 Jenkins 没装 HTTP Request 插件，
// 而 agent 镜像自带 curl，直接用 curl 少一个插件依赖（也不触发脚本审批）。
//
// 用法（Jenkinsfile）：
//   notifyOpenProject(status: currentBuild.currentResult)
//   notifyOpenProject(wpIds: '37', status: currentBuild.currentResult)
def call(Map cfg = [:]) {
    String baseUrl = cfg.baseUrl ?: 'http://openproject-web.openproject.svc.cluster.local'
    // OpenProject 校验 Host（host_name 设置），走 Service DNS 时必须显式带对外域名
    String opHost  = cfg.host ?: 'openproject.corp.local'
    String status  = cfg.status ?: 'SUCCESS'
    String wpIds   = cfg.wpIds ?: ''

    if (env.OPENPROJECT_ENABLED == 'false') {
        echo "[OpenProject] OPENPROJECT_ENABLED=false，跳过工单回写"
        return
    }

    // 1) 工单号：显式参数优先，否则从最近一次提交信息里找 OP#123
    if (!wpIds) {
        def msg = sh(returnStdout: true, script: "git log -1 --pretty=%B 2>/dev/null || true").trim()
        def m = (msg =~ /OP#(\d+)/)
        if (m.find()) {
            wpIds = m.group(1)
        }
    }
    if (!wpIds) {
        echo "[OpenProject] 提交信息里没有 OP#<id>，且未传 wpIds，跳过"
        return
    }

    def icon = (status == 'SUCCESS') ? '✅' : '❌'
    def comment = """${icon} **Jenkins ${status}** — ${env.JOB_NAME} #${env.BUILD_NUMBER}
- 分支: ${env.BRANCH_NAME ?: 'n/a'}
- 提交: ${env.GIT_SHORT ?: 'n/a'}
- 镜像: ${env.IMAGE_REF ?: 'n/a'}
- 制品: ${env.ARTIFACT_PATH ?: 'n/a'}
- 流水线: ${env.BUILD_URL ?: ''}${env.GITLAB_COMMIT_URL ? "\n- GitLab: ${env.GITLAB_COMMIT_URL}" : ''}
"""
    def payload = groovy.json.JsonOutput.toJson([comment: [raw: comment]])

    withCredentials([string(credentialsId: 'openproject-token', variable: 'OP_TOKEN')]) {
        wpIds.split(',').each { raw ->
            def id = raw.trim()
            if (!id) { return }
            // 用 --data-binary @- 从标准输入喂 JSON，避免命令行里出现大段中文
            def code = sh(returnStdout: true, script: """
set +x
printf '%s' '${payload.replace("'", "'\\''")}' \\
  | curl -sk --max-time 20 -o /tmp/op-resp.json -w '%{http_code}' \\
      -u "apikey:\${OP_TOKEN}" \\
      -X POST -H 'Content-Type: application/json' -H 'Host: ${opHost}' -H 'X-Forwarded-Proto: https' --data-binary @- \\
      '${baseUrl}/api/v3/work_packages/${id}/activities'
""").trim()
            if (code == '200' || code == '201') {
                echo "[OpenProject] 工单 #${id} 已回写评论（HTTP ${code}）"
            } else {
                echo "[OpenProject] 工单 #${id} 回写失败（HTTP ${code}）：${sh(returnStdout: true, script: 'head -c 300 /tmp/op-resp.json || true').trim()}"
                error("OpenProject 回写失败，HTTP ${code}")
            }
        }
    }
}
