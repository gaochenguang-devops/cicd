#!/usr/bin/env groovy
/**
 * publishToNexus —— 把 jar 按 Maven 坐标推到 Nexus（maven-releases / maven-snapshots）
 *
 * 与 publishArtifact（Artifactory Generic）的分工：
 *   Artifactory = 「这次构建交付了什么」的审计凭证（jar + sha256 + build-info）
 *   Nexus       = 「依赖怎么被消费」的 Maven 仓库本体（jar + pom，能被 mvn/gradle 直接依赖）
 *
 * 为什么用 curl 而不是 mvn deploy：
 *   agent 上跑 mvn 需要额外 settings.xml 和 pom 里的 distributionManagement；
 *   jar + 最小 pom 直接 PUT 到 Maven 布局路径，效果等价且不依赖构建产物结构。
 *
 * 三个要点（都踩过）：
 *   1) Jenkins agent 不解析 corp.local 域名 → 走 Service DNS + 显式 Host 头；
 *   2) Nexus 用 http 8081，网关在外面做 TLS，别在内部用 https；
 *   3) maven-releases 的 writePolicy 是 ALLOW_ONCE，同版本重复发布会 400，版本号必须带构建号。
 *
 * 用法：
 *   publishToNexus(appName: 'maven-demo', version: '1.0.42-abcd', jar: 'target/maven-demo.jar')
 */
def call(Map cfg) {
    if (!cfg.jar) {
        error('[publishToNexus] 缺少 jar 路径')
    }

    String group   = cfg.group   ?: 'com.corp'
    String app     = cfg.appName ?: error('[publishToNexus] 缺少 appName')
    String version = cfg.version ?: error('[publishToNexus] 缺少 version')
    String base    = cfg.nexusUrl ?: 'http://nexus.nexus.svc.cluster.local:8081'
    String repo    = cfg.repository ?: (version.contains('SNAPSHOT') ? 'maven-snapshots' : 'maven-releases')
    String path    = "${group.replace('.', '/')}/${app}/${version}"
    // Nexus Maven2 布局要求文件名必须是 <artifactId>-<version>.<ext>，直接用源 jar 名会被判 Invalid mavenPath

    String coord = "${group}:${app}:${version}"

    withCredentials([usernamePassword(
        credentialsId: cfg.credentialsId ?: 'nexus-deployer',
        usernameVariable: 'NX_USER',
        passwordVariable: 'NX_PASS'
    )]) {
        sh """
            set -e
            cat > pom.xml <<POM
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>${group}</groupId>
  <artifactId>${app}</artifactId>
  <version>${version}</version>
  <packaging>jar</packaging>
  <name>${app}</name>
  <description>published by Jenkins build ${env.BUILD_NUMBER} (${env.GIT_COMMIT ?: 'n/a'})</description>
</project>
POM
            up() {
              curl -sS -f --max-time 120 -u "\$NX_USER:\$NX_PASS" -H 'Host: nexus.corp.local' \
                --upload-file "\$1" "${base}/repository/${repo}/${path}/\$2"
            }
            up '${cfg.jar}' '${app}-${version}.jar'
            up 'pom.xml' '${app}-${version}.pom'
            echo "[publishToNexus] 已上传 ${coord} -> ${repo}"
        """

        // 回读：从 group 仓库读 pom，证明消费者能解析到
        String code = sh(
            script: """curl -s -o /dev/null -w '%{http_code}' --max-time 60 -u "\$NX_USER:\$NX_PASS" \
                -H 'Host: nexus.corp.local' '${base}/repository/maven-public/${path}/${app}-${version}.pom'""",
            returnStdout: true
        ).trim()
        if (code != '200') {
            error("[publishToNexus] 回读 ${coord} 失败，HTTP ${code}")
        }
    }

    echo "[publishToNexus] ${coord} 可被依赖：${base}/repository/maven-public/${path}/"
    return coord
}
