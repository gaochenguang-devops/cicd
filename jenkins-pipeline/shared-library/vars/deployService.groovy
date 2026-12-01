#!/usr/bin/env groovy
/**
 * deployService —— 按环境把应用部署进 K8s（Jenkins 直接 kubectl，不经 ArgoCD）
 *
 * 前置条件：
 *   Jenkins Pod 以 SA `jenkins-deployer` 运行，且该 SA 在目标命名空间有 ci-deployer Role；
 *   Pod 内有 kubectl 二进制（宿主 /usr/bin/kubectl 挂进 /usr/local/bin）。
 *   清单文件随应用仓库走：deployment.yaml 里的 __IMAGE__ / __REPLICAS__ / __ENV__ 由本步骤渲染。
 *
 * 环境映射是硬编码的（不用自由参数），避免"传错命名空间把测试包打到生产"：
 *   dev  → dev-app   1 副本
 *   test → test-app  1 副本
 *   prod → prod-app  2 副本
 *
 * 用法：
 *   deployService(environment: 'dev', image: env.IMAGE_REF, appName: 'maven-demo')
 */
def call(Map cfg) {
    String envName = cfg.environment
    if (!envName) {
        error('[deployService] 缺少 environment（dev/test/prod）')
    }

    Map envMap = [
        dev : [ns: 'dev-app',  replicas: 1],
        test: [ns: 'test-app', replicas: 1],
        prod: [ns: 'prod-app', replicas: 2]
    ]
    if (!envMap.containsKey(envName)) {
        error("[deployService] 不认识的环境: ${envName}（只支持 dev/test/prod）")
    }
    String ns = envMap[envName].ns as String
    Integer replicas = envMap[envName].replicas as Integer

    String app = cfg.appName ?: 'maven-demo'
    String image = cfg.image
    if (!image) {
        error('[deployService] 缺少 image（形如 harbor.corp.local/apps/maven-demo:1.0.42）')
    }
    String manifestDir = cfg.manifestDir ?: 'deploy'

    echo "[deployService] 环境=${envName} 命名空间=${ns} 副本=${replicas} 镜像=${image}"

    // 1) 渲染并下发（Service 幂等，Deployment 用占位符替换后 apply）
    sh """
        set -euo pipefail
        kubectl version --client=true --output=yaml | head -3
        kubectl -n ${ns} apply -f ${manifestDir}/service.yaml
        sed -e 's|__IMAGE__|${image}|g' \
            -e 's|__REPLICAS__|${replicas}|g' \
            -e 's|__ENV__|${envName}|g' \
            ${manifestDir}/deployment.yaml | kubectl -n ${ns} apply -f -
    """

    // 2) 等滚动完成：超时即失败，绝不带着半截状态往下走
    sh """
        set -euo pipefail
        kubectl -n ${ns} rollout status deploy/${app} --timeout=240s
        kubectl -n ${ns} get deploy/${app} -o jsonpath='{.spec.replicas}{" desired / "}{.status.readyReplicas}{" ready\\n"}'
        kubectl -n ${ns} get pods -l app=${app} -o wide
    """

    // 3) 应用级冒烟：容器内 curl 集群内 Service，看 /healthz 是否 200
    String health = sh(
        script: """curl -sS --max-time 5 -o /dev/null -w '%{http_code}' http://${app}.${ns}.svc.cluster.local:8080/healthz""",
        returnStdout: true
    ).trim()
    echo "[deployService] /healthz HTTP=${health}"
    if (health != '200') {
        sh "kubectl -n ${ns} logs deploy/${app} --tail=50 || true"
        error("[deployService] ${envName} 冒烟失败：/healthz 返回 ${health}")
    }

    String body = sh(
        script: """curl -sS --max-time 5 http://${app}.${ns}.svc.cluster.local:8080/""",
        returnStdout: true
    ).trim()
    echo "[deployService] / 响应: ${body}"

    return [namespace: ns, replicas: replicas, health: health, body: body]
}
