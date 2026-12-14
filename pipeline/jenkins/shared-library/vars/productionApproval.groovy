#!/usr/bin/env groovy
/**
 * productionApproval —— 生产发布邮件审批
 *
 * 流程：
 *   1) 给指定管理员发 HTML 审批邮件（含构建信息 + 直达审批页链接）；
 *   2) 在 Jenkins 里挂起 input，只有 approverGroup 组成员能批准/驳回；
 *   3) 批准 → 返回审批人，流水线继续部署；驳回/超时 → 发结果邮件并让构建失败。
 *
 * 安全边界：
 *   - 邮件里不放 token，链接只是 Jenkins 构建的 /input/ 页面；点开必须登录 Jenkins，
 *     最终能否点“批准”由 Jenkins matrix 授权 + input submitter 双重限制；
 *   - 收件人来自环境变量 PROD_APPROVER_EMAILS（由 Secret 注入），不在 Jenkinsfile 里写死个人邮箱。
 *
 * 用法：
 *   env.PROD_APPROVER = productionApproval(
 *       appName:'maven-demo', version:env.APP_VERSION, image:env.IMAGE_REF,
 *       artifact:env.ARTIFACT_PATH, branch:env.APP_BRANCH, commit:env.GIT_SHORT,
 *       approvers:env.PROD_APPROVER_EMAILS, approverGroup:'platform-admins',
 *       timeoutMinutes:240
 *   )
 */
def call(Map cfg) {
    String app      = cfg.appName ?: 'maven-demo'
    String version  = cfg.version ?: 'unknown'
    String image    = cfg.image ?: 'unknown'
    String artifact = cfg.artifact ?: 'unknown'
    String branch   = cfg.branch ?: 'unknown'
    String commit   = cfg.commit ?: 'unknown'
    String group    = cfg.approverGroup ?: 'platform-admins'
    String approvers = cfg.approvers ?: env.PROD_APPROVER_EMAILS ?: 'platform-admins@corp.local'
    String fromAddr  = cfg.from ?: env.SMTP_FROM ?: env.SMTP_USER ?: 'jenkins@corp.local'
    Integer waitMin  = (cfg.timeoutMinutes ?: 240) as Integer

    String buildUrl = env.BUILD_URL ?: ''
    String inputUrl = "${buildUrl}input/"
    String subject  = "[生产发布审批] ${app}:${version} → prod-app"

    String requester = 'Jenkins 定时/自动触发'
    try {
        def causes = currentBuild.getBuildCauses()
        def userCause = causes.find { it.class.simpleName == 'UserIdCause' }
        if (userCause && userCause.userId) {
            requester = userCause.userId
        }
    } catch (Throwable ignored) { }

    String html = """
<!DOCTYPE html>
<html><body style="margin:0;padding:0;background:#f4f6f8;font-family:-apple-system,'Segoe UI',Roboto,'Helvetica Neue',Arial,sans-serif;color:#1f2937;">
  <div style="max-width:640px;margin:24px auto;background:#ffffff;border:1px solid #e5e7eb;border-radius:10px;overflow:hidden;">
    <div style="background:#0f172a;color:#ffffff;padding:20px 28px;">
      <div style="font-size:13px;letter-spacing:.08em;color:#93c5fd;">PRODUCTION RELEASE APPROVAL</div>
      <div style="font-size:22px;font-weight:600;margin-top:6px;">生产发布审批</div>
      <div style="font-size:13px;color:#cbd5e1;margin-top:6px;">${htmlEscape(app)} ${htmlEscape(version)} → prod-app</div>
    </div>
    <div style="padding:24px 28px;">
      <p style="margin:0 0 18px;font-size:14px;line-height:1.7;">
        构建已通过打包、Sonar 门禁、镜像构建与制品发布，<b>等待生产发布审批</b>。
        请确认下方构建信息后选择“批准发布”或“驳回”。
      </p>
      <table style="width:100%;border-collapse:collapse;font-size:13px;">
        <tr><td style="padding:8px 0;color:#6b7280;width:92px;">应用</td><td style="padding:8px 0;font-weight:600;">${htmlEscape(app)}</td></tr>
        <tr><td style="padding:8px 0;color:#6b7280;">版本</td><td style="padding:8px 0;font-family:ui-monospace,Consolas,monospace;">${htmlEscape(version)}</td></tr>
        <tr><td style="padding:8px 0;color:#6b7280;">分支 / 提交</td><td style="padding:8px 0;font-family:ui-monospace,Consolas,monospace;">${htmlEscape(branch)} / ${htmlEscape(commit)}</td></tr>
        <tr><td style="padding:8px 0;color:#6b7280;">镜像</td><td style="padding:8px 0;font-family:ui-monospace,Consolas,monospace;word-break:break-all;">${htmlEscape(image)}</td></tr>
        <tr><td style="padding:8px 0;color:#6b7280;">制品</td><td style="padding:8px 0;font-family:ui-monospace,Consolas,monospace;word-break:break-all;">${htmlEscape(artifact)}</td></tr>
        <tr><td style="padding:8px 0;color:#6b7280;">构建号</td><td style="padding:8px 0;">#${env.BUILD_NUMBER}（${htmlEscape(requester)} 发起）</td></tr>
        <tr><td style="padding:8px 0;color:#6b7280;">目标环境</td><td style="padding:8px 0;">prod-app（2 副本）</td></tr>
      </table>
      <div style="text-align:center;margin:28px 0 8px;">
        <a href="${inputUrl}" style="display:inline-block;background:#2563eb;color:#ffffff;text-decoration:none;font-size:15px;font-weight:600;padding:13px 30px;border-radius:8px;">前往审批（批准 / 驳回）</a>
      </div>
      <p style="margin:14px 0 0;font-size:12px;line-height:1.7;color:#6b7280;text-align:center;">
        链接打开后需登录 Jenkins；仅 <b>${htmlEscape(group)}</b> 组成员可操作。<br/>
        超过 <b>${waitMin} 分钟</b> 未处理，构建按驳回终止。
      </p>
    </div>
    <div style="padding:14px 28px;background:#f9fafb;border-top:1px solid #e5e7eb;font-size:12px;color:#9ca3af;">
      构建页面：<a href="${buildUrl}" style="color:#2563eb;">${buildUrl}</a>
    </div>
  </div>
</body></html>
"""

    emailext(
        to: approvers,
        from: fromAddr,
        replyTo: fromAddr,
        subject: subject,
        mimeType: 'text/html',
        body: html
    )
    echo "[productionApproval] 审批邮件已发送至 ${approvers}，等待 ${group} 组成员处理（最长 ${waitMin} 分钟）"

    String approver = 'unknown'
    try {
        timeout(time: waitMin, unit: 'MINUTES') {
            def result = input(
                message: "确认发布 ${app}:${version} 到【生产 prod-app】？",
                ok: '批准发布',
                submitter: group,
                submitterParameter: 'PROD_APPROVER'
            )
            approver = (result instanceof Map ? result['PROD_APPROVER'] : result)?.toString()
            if (!approver) {
                approver = 'unknown'
            }
        }
    } catch (org.jenkinsci.plugins.workflow.steps.FlowInterruptedException e) {
        String cause = e.cause?.class?.simpleName ?: e.class.simpleName
        boolean timeout = cause.toLowerCase().contains('timeout')
        String reason = timeout ? "超过 ${waitMin} 分钟未审批，自动驳回" : "管理员驳回"
        echo "[productionApproval] 未批准：${reason}（${cause}）"
        emailext(
            to: approvers,
            from: fromAddr,
            replyTo: fromAddr,
            subject: "[生产发布已终止] ${app}:${version}（${reason}）",
            mimeType: 'text/html',
            body: """
<html><body style="font-family:-apple-system,'Segoe UI',Arial,sans-serif;color:#1f2937;">
  <div style="max-width:620px;margin:24px auto;padding:24px;border:1px solid #fecaca;border-radius:10px;background:#fff;">
    <div style="font-size:20px;font-weight:600;color:#b91c1c;">生产发布未执行</div>
    <p style="font-size:14px;line-height:1.7;margin:14px 0;">
      <b>${htmlEscape(app)}:${htmlEscape(version)}</b> 发往 <b>prod-app</b> 的申请已终止：<b>${htmlEscape(reason)}</b>。
    </p>
    <p style="font-size:13px;color:#6b7280;line-height:1.7;">
      构建 #${env.BUILD_NUMBER} 已失败，未执行任何生产变更。<br/>
      构建页面：<a href="${buildUrl}" style="color:#2563eb;">${buildUrl}</a>
    </p>
  </div>
</body></html>
"""
        )
        error("生产发布未获批准：${reason}")
    }

    emailext(
        to: approvers,
        from: fromAddr,
        replyTo: fromAddr,
        subject: "[生产发布已批准] ${app}:${version} → prod-app",
        mimeType: 'text/html',
        body: """
<html><body style="font-family:-apple-system,'Segoe UI',Arial,sans-serif;color:#1f2937;">
  <div style="max-width:620px;margin:24px auto;padding:24px;border:1px solid #bbf7d0;border-radius:10px;background:#fff;">
    <div style="font-size:20px;font-weight:600;color:#166534;">生产发布已批准</div>
    <p style="font-size:14px;line-height:1.7;margin:14px 0;">
      <b>${htmlEscape(app)}:${htmlEscape(version)}</b> 已由 <b>${htmlEscape(approver)}</b> 批准，流水线继续部署到 <b>prod-app</b>。
    </p>
    <p style="font-size:13px;color:#6b7280;line-height:1.7;">
      构建 #${env.BUILD_NUMBER}：<a href="${buildUrl}" style="color:#2563eb;">${buildUrl}</a>
    </p>
  </div>
</body></html>
"""
    )
    echo "[productionApproval] 已由 ${approver} 批准，继续部署"
    return approver
}

private String htmlEscape(String value) {
    return (value ?: '')
        .replace('&', '&amp;')
        .replace('<', '&lt;')
        .replace('>', '&gt;')
        .replace('"', '&quot;')
}
