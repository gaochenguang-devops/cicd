# demo-maven —— 平台标准流水线的演示工程

一个极小的 Java 21 / Maven 工程，用来验证 `platform-lib` 共享库的 8 段流水线：
参数校验 → 代码拉取 → Maven 打包（Nexus 私服）→ Sonar 扫描与质量门禁 →
发布 jar 到 Artifactory → 取回 jar 构建镜像推 Harbor → 生产审批 → Helm 部署到 K8s。

## 流水线各阶段做了什么

| 阶段 | 关键动作 |
|---|---|
| ① 参数校验 | 校验分支与环境组合（dev/test/prod）、版本号格式、必需变量 |
| ② 代码拉取 | `gitCheckout` 取 `dev` 分支，记录 commit 短 sha |
| ③ Maven 打包 | `-s settings.xml`，依赖强制走 Nexus `maven-public`；构建后核对日志，出现 `Downloading from central` 直接失败 |
| ④ Sonar + 门禁 | 扫描后查 `api/qualitygates/project_status`，非 `OK` 立即中断 |
| ⑤ 发布 jar | jar + `.sha256` + build-info 推 Artifactory `build-artifacts` |
| ⑥ 构建镜像 | `fetchArtifact` 从 Artifactory 取 jar 并校验 sha256 / MANIFEST，用 `Dockerfile.runtime` 在 Kaniko 里构建，推 Harbor |
| ⑦ 生产审批 | 仅 `prod`：邮件 + Jenkins `input`，等人工点批准（超时 30 分钟自动放弃） |
| ⑧ Helm 部署 | `helm upgrade --install --wait --atomic`，选 `values-<env>.yaml`，部署后 `helm status` + `rollout status` + `/healthz` 冒烟；失败自动回滚 |

## 版本与产物的对应关系

版本号 `1.0.<BUILD_NUMBER>`，一次构建在全链路用同一个版本，回滚时四处对齐：

- git 提交：`dev` 分支当次 HEAD
- jar：`build-artifacts/maven-demo/<branch>/1.0.<N>/maven-demo-1.0.<N>.jar`
- 镜像：`192.168.200.12:30090/apps/maven-demo:1.0.<N>-<sha8>`
- Helm release：`maven-demo`（命名空间 `dev-app` / `test-app` / `prod-app`）

## Helm chart

`helm/maven-demo/`，按环境给不同的 `values-<env>.yaml`：

| 环境 | 命名空间 | 副本数 | DEPLOY_ENV |
|---|---|---|---|
| dev | `dev-app` | 1 | `dev` |
| test | `test-app` | 1 | `test` |
| prod | `prod-app` | 2 | `prod` |

`fullnameOverride: maven-demo` 是刻意的：Deployment 的 `spec.selector` 不可变，改名会在升级时报
selector 冲突。`app: maven-demo` 这个 label 也保持与历史一致，老的 `kubectl get deploy -l app=maven-demo`
依然可用。

## 本地跑

```bash
mvn -B clean package                       # 编译 + 单测，产出 target/maven-demo.jar
mvn -B -s settings.xml clean package       # 依赖走内网 Nexus（需 NEXUS_USER / NEXUS_PASS）
helm lint helm/maven-demo
helm template maven-demo helm/maven-demo -n dev-app -f helm/maven-demo/values-dev.yaml --set image.tag=test
```

## 需要淘汰的旧文件

`deploy/deployment.yaml`、`deploy/service.yaml` 是改 Helm 之前的 kubectl 清单，新流水线不再使用，
保留仅为对照（ArgoCD 不使用本仓库，不会误同步）。

## Jenkins 上跑

Job 名 `maven-demo-pipeline`，SCM 指向本仓库，脚本路径 `Jenkinsfile`。
版本号自动取 `1.0.<BUILD_NUMBER>`，镜像 tag 与制品路径都跟它走，便于回滚对齐。