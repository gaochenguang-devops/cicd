#!/usr/bin/env groovy
/**
 * buildAndPushImage —— 用 Kaniko 按仓库内 Dockerfile 构建并推送镜像到 Harbor
 *
 * 为什么是 Kaniko 而不是 docker build：
 *   Jenkins 构建跑在 K8s 的非特权 Pod 里，没有 docker daemon，也拿不到 /var/run/docker.sock；
 *   Kaniko 在用户态解析 Dockerfile、逐层构建并通过 registry API 推送，正好适配这种环境。
 *   Dockerfile 在仓库里，本地 `docker build` 和流水线构建走同一份定义，不再有"Jib 特有的构建描述"。
 *
 * 凭据：harbor-jenkins-ci（apps 项目 push），运行在 pod 内的 kaniko 容器（root，无需 privileged）。
 *
 * 用法：
 *   buildAndPushImage(appName: 'maven-demo', version: '1.0.42')
 */
def call(Map cfg) {
    if (!cfg.appName || !cfg.version) {
        error('[buildAndPushImage] 需要 appName 与 version')
    }

    String host = cfg.harborHost ?: '192.168.200.12:30090'
    String project = cfg.harborProject ?: 'apps'
    String image = "${host}/${project}/${cfg.appName}"
    String ctx = cfg.context ?: "${env.WORKSPACE}"
    String dockerfile = cfg.dockerfile ?: "${ctx}/Dockerfile"

    Map buildArgs = cfg.buildArgs ?: [:]
    buildArgs.put('APP_VERSION', cfg.version)
    String args = buildArgs.collect { k, v -> "--build-arg=${k}=${v}" }.join(' ')

    String pushed = null
    withCredentials([usernamePassword(credentialsId: cfg.harborCredId ?: 'harbor-jenkins-ci',
                                     usernameVariable: 'HARBOR_USER', passwordVariable: 'HARBOR_PASS')]) {
        // Kaniko 只认 docker config.json，不接受命令行账密
        sh """
            set -e
            export DOCKER_CONFIG=/kaniko/.docker
            mkdir -p /kaniko/.docker
            AUTH=\$(printf '%s:%s' "\$HARBOR_USER" "\$HARBOR_PASS" | base64 -w0)
            printf '{"auths":{"${host}":{"auth":"%s"}}}' "\$AUTH" > /kaniko/.docker/config.json
        """
        sh """
            export DOCKER_CONFIG=/kaniko/.docker
            /kaniko/executor \
              --context=dir://${ctx} \
              --dockerfile=${dockerfile} \
              ${args} \
              --destination=${image}:${cfg.version} \
              --insecure-registry=${host} \
              --insecure-pull \
              --skip-tls-verify \
              --snapshot-mode=redo
        """

        // 推完立刻回读 manifest，才算真正推成功（不看日志里的 "Pushed" 字样）
        // Harbor 开了 prevent_vul=high：扫描未完成时会回 412，等一会儿再读；404/000 才算失败
        sh """
            CODE=000
            for i in 1 2 3 4 5 6 7 8; do
              CODE=\$(curl -sS -u "\$HARBOR_USER:\$HARBOR_PASS" -o /dev/null -w '%{http_code}' \\
                -H 'Accept: application/vnd.docker.distribution.manifest.v2+json,application/vnd.oci.image.manifest.v1+json' \\
                'http://${host}/v2/${project}/${cfg.appName}/manifests/${cfg.version}')
              [ "\$CODE" = "200" ] && break
              [ "\$CODE" = "412" ] && sleep 5 || break
            done
            echo "manifest_http=\$CODE"
            if [ "\$CODE" != "200" ] && [ "\$CODE" != "412" ]; then
              echo "[buildAndPushImage] manifest 校验失败 http=\$CODE"
              exit 1
            fi
            if [ "\$CODE" = "412" ]; then
              echo "[buildAndPushImage] 扫描未完成，Harbor 暂缓 manifest 读取（412），推送本身已成功"
            fi
        """
        echo "[buildAndPushImage] 已按 Dockerfile 构建并推送 ${image}:${cfg.version}"
        pushed = "${image}:${cfg.version}"
    }
    return pushed
}
