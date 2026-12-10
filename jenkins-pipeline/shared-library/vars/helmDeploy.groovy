#!/usr/bin/env groovy
/**
 * helmDeploy —— 用 Helm 把应用部署进 K8s，替换原来的 kubectl apply 方式
 *
 * 为什么换成 Helm：
 *   1) 一次 helm upgrade 就是一个「版本」，helm history / helm rollback 直接可用，
 *      不用再手工存渲染后的 yaml 当"上一版"；
 *   2) 环境差异（副本数、DEPLOY_ENV）收敛到 values-<env>.yaml，Jenkinsfile 里不再拼 sed；
 *   3) --atomic 保证失败自动回滚，不会留下"升级到一半"的 Deployment。
 *
 * 环境映射是硬编码的（不用自由参数），避免传错命名空间把测试包打到生产：
 *   dev  → dev-app   test → test-app   prod → prod-app
 *
 * 用法：
 *   helmDeploy(environment: 'dev', version: '1.0.42', appName: 'maven-demo')
 *   helmDeploy(environment: 'prod', version: '1.0.42', image: '192.168.200.12:30090/apps/maven-demo:1.0.42')
 */
def call(Map cfg) {
    String envName = cfg.environment
    if (!envName) {
        error('[helmDeploy] 缺少 environment（dev/test/prod）')
    }

    Map envMap = [
        dev : [ns: 'dev-app'],
        test: [ns: 'test-app'],
        prod: [ns: 'prod-app']
    ]
    if (!envMap.containsKey(envName)) {
        error("[helmDeploy] 不认识的环境: ${envName}（只支持 dev/test/prod）")
    }
    String ns = envMap[envName].ns as String

    String app        = cfg.appName ?: 'maven-demo'
    String release    = cfg.releaseName ?: app
    String chartPath  = cfg.chartPath ?: "${env.WORKSPACE}/helm/${app}"
    String valuesFile = cfg.valuesFile ?: "${chartPath}/values-${envName}.yaml"
    String waitFor    = cfg.timeout ?: '5m'

    // tag 优先级：显式 version > 从 image 里切 > 报错
    String tag = cfg.version
    if (!tag && cfg.image) {
        tag = cfg.image.tokenize(':')[-1]
    }
    if (!tag) {
        error('[helmDeploy] 需要 version（镜像 tag）或 image')
    }
    String repo = cfg.imageRepository ?: "192.168.200.12:30090/apps/${app}"

    echo "[helmDeploy] 环境=${envName} 命名空间=${ns} release=${release} tag=${tag}"

    // 1) 渲染预览：把最终会下发的内容里最关键的几行打出来，出问题不用回看 chart
    sh """
        set -e
        helm template '${release}' '${chartPath}' \\
          -n '${ns}' \\
          -f '${valuesFile}' \\
          --set image.repository='${repo}' \\
          --set image.tag='${tag}' \\
          | grep -E '^kind:|^  name:|image:|replicas:|DEPLOY_ENV' | head -20
    """

    // 2) 升级：--install 首次即创建，--atomic 失败自动回滚，--wait 等 Pod 真就绪
    //    输出直接进构建日志（不捕获，避免 CPS 下遍历大文本）
    sh """#!/bin/bash
        set -euo pipefail
        helm upgrade --install '${release}' '${chartPath}' \\
          -n '${ns}' \\
          -f '${valuesFile}' \\
          --set image.repository='${repo}' \\
          --set image.tag='${tag}' \\
          --wait --atomic --timeout ${waitFor}
    """

    // 3) 复核：release 状态 + Deployment 实际镜像 + Pod 列表 + 滚动结果
    sh """#!/bin/bash
        set -uo pipefail
        echo "--- helm release ---"
        helm -n '${ns}' list -f '^${release}\$' --short 2>/dev/null || true
        helm -n '${ns}' status '${release}' --show-resources=false 2>/dev/null | grep -E 'STATUS|REVISION|LAST DEPLOYED' || true
        echo "--- deployment ---"
        kubectl -n '${ns}' get deploy '${app}' \\
          -o jsonpath='image={.spec.template.spec.containers[0].image}{"\\n"}desired={.spec.replicas}{" ready="}{.status.readyReplicas}{"\\n"}'
        kubectl -n '${ns}' get pods -l app='${app}' --no-headers
        kubectl -n '${ns}' rollout status deploy/'${app}' --timeout=120s
    """

    // 4) 应用级冒烟：集群内 curl Service，确认真的能对外服务
    String health = sh(
        script: "curl -sS --max-time 5 -o /dev/null -w '%{http_code}' http://${app}.${ns}.svc.cluster.local:8080/healthz || echo 000",
        returnStdout: true
    ).trim()
    echo "[helmDeploy] /healthz HTTP=${health}"
    if (health != '200') {
        sh "kubectl -n ${ns} logs deploy/${app} --tail=50 || true"
        error("[helmDeploy] ${envName} 冒烟失败：/healthz 返回 ${health}")
    }

    String body = sh(
        script: "curl -sS --max-time 5 http://${app}.${ns}.svc.cluster.local:8080/ || echo '(空)'",
        returnStdout: true
    ).trim()
    echo "[helmDeploy] / 响应: ${body}"

    // 5) 取 revision：helm list 的 JSON 里抠出来，用于回滚时的参照
    String listJson = sh(
        script: "helm -n '${ns}' list -f '^${release}\$' -o json || echo '[]'",
        returnStdout: true
    ).trim()
    def m = (listJson =~ /"revision":"(\d+)"/)
    String revision = m.find() ? m.group(1) : '?'

    return [namespace: ns, release: release, revision: revision, tag: tag, health: health, body: body]
}