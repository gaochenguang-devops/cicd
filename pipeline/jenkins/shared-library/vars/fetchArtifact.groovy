#!/usr/bin/env groovy
/**
 * fetchArtifact —— 从 Artifactory 下载构建产物（jar）并做完整性校验
 *
 * 为什么单独一步：
 *   "构建镜像"不再依赖源码工作区，只依赖 Artifactory 里那份已被审计过的 jar。
 *   镜像可以随时从那一次的制品重建，源码删了也不影响；也保证「部署的东西 = 发布的东西」。
 *
 * 校验：
 *   1) sha256 —— Artifactory 上的 .sha256 与本地算出来的必须一致，不一致直接失败；
 *   2) MANIFEST —— 必须含 Main-Class，否则镜像起来 java -jar 会失败（提前拦，而不是等 Pod CrashLoop）。
 *
 * 用法：
 *   String jar = fetchArtifact(appName: 'maven-demo', version: '1.0.42', branch: 'dev')
 * 产出：
 *   <targetDir>/app.jar（固定名，供 Dockerfile COPY）
 */
def call(Map cfg) {
    if (!cfg.appName || !cfg.version) {
        error('[fetchArtifact] 需要 appName 与 version')
    }

    String host      = cfg.artifactoryHost ?: 'http://192.168.200.12:30092'
    String repo      = cfg.artifactoryRepo ?: 'build-artifacts'
    String branch    = (cfg.branch ?: 'main').replaceAll('/', '_')
    String app       = cfg.appName
    String targetDir = cfg.targetDir ?: 'runtime'
    String jarName   = cfg.jarName ?: 'app.jar'
    String remoteJar = cfg.jarNameRemote ?: (app + '.jar')

    String base   = "${host}/artifactory/${repo}/${app}/${branch}/${cfg.version}"
    String jarUrl = "${base}/${remoteJar}"
    String outPath = "${targetDir}/${jarName}"

    echo "[fetchArtifact] 下载 ${jarUrl}"

    withCredentials([usernamePassword(
        credentialsId: cfg.artifactoryCredId ?: 'artifactory-admin',
        usernameVariable: 'ARTI_USER',
        passwordVariable: 'ARTI_PASS'
    )]) {
        sh """
            set -euo pipefail
            mkdir -p ${targetDir}
            ABS="\$PWD/${outPath}"

            curl -sS -f -u "\$ARTI_USER:\$ARTI_PASS" -o "\$ABS" '${jarUrl}'
            curl -sS -f -u "\$ARTI_USER:\$ARTI_PASS" -o "\$ABS.remote.sha256" '${jarUrl}.sha256'

            EXPECT=\$(awk '{print \$1}' "\$ABS.remote.sha256" | tr -d '\\r')
            ACTUAL=\$(sha256sum "\$ABS" | awk '{print \$1}')
            SIZE=\$(wc -c < "\$ABS")

            echo "[fetchArtifact] 大小   = \${SIZE} B"
            echo "[fetchArtifact] 远端 sha = \${EXPECT}"
            echo "[fetchArtifact] 本地 sha = \${ACTUAL}"

            if [ "\$EXPECT" != "\$ACTUAL" ]; then
              echo "[fetchArtifact] sha256 不一致，制品损坏或被替换，中止"
              exit 1
            fi
            rm -f "\$ABS.remote.sha256"

            # MANIFEST 校验用 JDK 自带 jar 命令（agent 镜像里没有 unzip）
            MF=\$(mktemp -d)
            ( cd "\$MF" && jar xf "\$ABS" META-INF/MANIFEST.MF ) >/dev/null 2>&1 || true
            if grep -q '^Main-Class:' "\$MF/META-INF/MANIFEST.MF" 2>/dev/null; then
              echo "[fetchArtifact] MANIFEST 含 Main-Class，可 java -jar"
            else
              echo "[fetchArtifact] MANIFEST 里没有 Main-Class，java -jar 会失败"
              rm -rf "\$MF"; exit 1
            fi
            rm -rf "\$MF"

            echo "[fetchArtifact] 校验通过：${app} ${cfg.version}"
        """
    }

    return "${env.WORKSPACE}/${outPath}"
}