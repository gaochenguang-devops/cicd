# platform-lib —— 平台流水线共享库

Jenkins 全局共享库（Global Shared Library），把"构建镜像、发制品、跑扫描"这类重复逻辑从
Jenkinsfile 里抽出来，业务仓库只声明阶段顺序与少量参数。

```
vars/                          # 可直接在 Jenkinsfile 里调用的全局步骤
  gitCheckout.groovy           # 统一代码拉取（分支 / 浅克隆 / 凭据）
  sonarScan.groovy             # Sonar 扫描 + 质量门禁判定（不过即 error）
  mavenPackage.groovy          # mvn clean package（可指定 settings.xml 走 Nexus）+ 归档 jar
  publishArtifact.groovy       # jar + sha256 + build-info 推 Artifactory
  fetchArtifact.groovy         # 从 Artifactory 取 jar，校验 sha256 与 MANIFEST
  buildAndPushImage.groovy     # Kaniko 按 Dockerfile 构建并推 Harbor（无 docker daemon）
  helmDeploy.groovy            # helm upgrade --install --wait --atomic + 冒烟
  deployService.groovy         # 旧的 kubectl apply 方式（保留，新流水线不再使用）
  productionApproval.groovy    # 生产审批（邮件 + input）
  publishToNexus.groovy        # 按 Maven 坐标推 jar 到 Nexus
  notifyOpenProject.groovy     # 工单回写
src/com/corp/platform/
  Defaults.groovy              # 地址/凭据 ID/路径约定（换环境只改这里）
local-test/                    # 本地调试工具（不需要 Jenkins 即可跑 vars/src）
```

## 在 Jenkinsfile 里用

```groovy
@Library('platform-lib') _

pipeline {
    agent any
    stages {
        stage('① 代码拉取') { steps { script { gitCheckout(repo: 'http://192.168.200.12/root/demo-maven.git') } } }
        stage('② Sonar')    { steps { script { sonarScan(appName: 'demo', version: '1.0.1') } } }
        stage('③ 打包')     { steps { script { mavenPackage(appName: 'demo', version: '1.0.1') } } }
        stage('④ 镜像')     { steps { script { buildAndPushImage(appName: 'demo', version: '1.0.1') } } }
        stage('⑤ 制品')     { steps { script { publishArtifact(appName: 'demo', version: '1.0.1', jar: 'target/demo.jar') } } }
    }
}
```

## 制品驱动的发布形态（demo-maven 当前用法）

镜像不再从源码工作区构建，而是从 Artifactory 里那份已被审计的 jar 构建：

```groovy
// ③ 打包：依赖强制走 Nexus
withCredentials([usernamePassword(credentialsId: 'nexus-deployer',
        usernameVariable: 'NEXUS_USER', passwordVariable: 'NEXUS_PASS')]) {
    env.JAR_PATH = mavenPackage(appName: 'maven-demo', version: env.APP_VERSION, settingsFile: 'settings.xml')
}

// ⑤ 发布 jar
env.ARTIFACT_PATH = publishArtifact(appName: 'maven-demo', version: env.APP_VERSION,
                                     branch: env.APP_BRANCH, jar: env.JAR_PATH)

// ⑥ 取回 jar 构建镜像（jnlp 容器里下载，kaniko 容器里构建）
env.RUNTIME_JAR = fetchArtifact(appName: 'maven-demo', version: env.APP_VERSION,
                                branch: env.APP_BRANCH, targetDir: 'runtime')
sh 'cp Dockerfile.runtime runtime/Dockerfile'
container('kaniko') {
    env.IMAGE_REF = buildAndPushImage(appName: 'maven-demo', version: env.APP_VERSION,
                                      context: "${env.WORKSPACE}/runtime",
                                      dockerfile: "${env.WORKSPACE}/runtime/Dockerfile")
}

// ⑧ Helm 部署
helmDeploy(environment: 'dev', appName: 'maven-demo', version: env.APP_VERSION)
```

`mavenPackage` 额外做一件事：构建完 grep 日志，出现 `Downloading from central` 直接失败，
避免"以为走了 Nexus，其实在连公网"。

## Helm 部署的环境约定

`helmDeploy` 把环境到命名空间的映射写死，不接受自由参数：

| 参数 | 命名空间 | 副本数（来自 values） |
|---|---|---|
| `dev` | `dev-app` | 1 |
| `test` | `test-app` | 1 |
| `prod` | `prod-app` | 2 |

调用方只传 `environment / version / appName`，镜像仓库与 chart 路径都有默认值。

## 约定的凭据 ID（Jenkins 全局凭据）

| ID | 类型 | 用途 |
|---|---|---|
| `gitlab-pat` | UsernamePassword（`root` + PAT） | 拉私有仓库 |
| `harbor-jenkins-ci` | UsernamePassword（`robot$apps+jenkins-ci`） | 推业务镜像 |
| `harbor-lib-pull` | UsernamePassword（`robot$library+jenkins-lib-pull`） | 拉基础镜像 |
| `sonar-token` | String（`squ_...`） | 扫描与门禁查询 |
| `artifactory-admin` | UsernamePassword | 上传/下载制品 |
| `nexus-deployer` | UsernamePassword | Maven 从 Nexus 拉依赖 |

## 修改生效方式

共享库是"下次构建才生效"：改完 push 到 `main`，下次 pipeline 运行时会重新 clone。

本地改完先跑一遍语法检查和 mock 执行，比推上去等 Jenkins 快得多：

```powershell
cd local-test
.\run.ps1 check
.\run.ps1 vars helmDeploy -Cfg '{"environment":"dev","version":"1.0.99"}'
```

详见 [`local-test/README.md`](local-test/README.md)。