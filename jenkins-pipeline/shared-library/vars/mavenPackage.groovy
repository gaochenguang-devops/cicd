#!/usr/bin/env groovy
/**
 * mavenPackage —— 编译 + 单测 + 打包（失败即中断流水线）
 *
 * 依赖来源：传了 settingsFile 就强制走内网 Nexus（mirrorOf=*），并在构建后核对日志：
 *   - 命中 "Downloading from nexus" 的次数会打印出来；
 *   - 只要出现 "Downloading from central"，直接失败 —— 说明 mirror 没生效，
 *     构建实际在连公网，这种"看起来成功了"的情况必须当场拦住。
 *
 * 用法：
 *   withCredentials([usernamePassword(credentialsId: 'nexus-deployer',
 *       usernameVariable: 'NEXUS_USER', passwordVariable: 'NEXUS_PASS')]) {
 *       mavenPackage(appName: 'maven-demo', version: '1.0.42', settingsFile: 'settings.xml')
 *   }
 * 产出：
 *   target/maven-demo.jar（由 pom 的 finalName 决定），并归档到 Jenkins 构建产物
 */
def call(Map cfg) {
    if (!cfg.appName) {
        error('[mavenPackage] 缺少必填参数 appName')
    }

    String mvn      = cfg.mvn ?: 'mvn'
    String settings = cfg.settingsFile ? "-s ${cfg.settingsFile}" : ''
    String goals    = cfg.goals ?: 'clean package'
    String log      = 'mvn-build.log'

    // 用 bash + pipefail：否则管道取的是 tee 的退出码，Maven 失败会被吞掉
    sh """#!/bin/bash
        set -euo pipefail
        ${mvn} -B -ntp ${settings} ${goals} 2>&1 | tee ${log}
    """

    // 依赖来源核对（只统计，不改构建结果）
    String nexusHits = sh(
        script: "grep -c 'Downloading from nexus' ${log} || true",
        returnStdout: true
    ).trim()
    echo "[mavenPackage] 从 Nexus 拉取依赖/插件 ${nexusHits} 次"

    if (cfg.settingsFile) {
        String centralHits = sh(
            script: "grep -c 'Downloading from central' ${log} || true",
            returnStdout: true
        ).trim()
        if (centralHits != '0') {
            error("[mavenPackage] 有 ${centralHits} 次依赖来自公网 central，settings.xml 的 mirror 没生效")
        }
        if (nexusHits == '0') {
            echo "[mavenPackage] 提示：本次未触发下载（本地仓库已有全部依赖）"
        }
    } else {
        echo "[mavenPackage] 未指定 settingsFile，依赖可能走公网 Maven Central"
    }

    // 归档 jar；单测报告只留在日志里（未装 junit 插件，不用 junit 步骤）
    archiveArtifacts artifacts: 'target/*.jar', fingerprint: true, allowEmptyArchive: false

    echo "[mavenPackage] 打包完成：target/${cfg.appName}.jar (version ${cfg.version})"
    return "target/${cfg.appName}.jar"
}
