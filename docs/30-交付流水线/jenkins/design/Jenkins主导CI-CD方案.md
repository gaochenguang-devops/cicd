---
title: Jenkins 主导的 CI/CD：GitLab 拉码 → Jenkins 构建 → 按环境部署
service: jenkins
type: design
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-01
---

# Jenkins 主导的 CI/CD：GitLab 拉码 → Jenkins 构建 → 按环境部署

> 目标：**GitLab 只当源码仓库**；编译、打包、Sonar 质量门禁、制品上传、镜像推送、部署**全部由 Jenkins 做**；
> 每次构建可以选 `dev / test / prod`，生产必须过人工审批。门禁不过不推镜像（§5.1、§7.4 有红/绿实测）；覆盖 dev/test 部署与 prod 审批实测。
>
> 本文所有命令都在本仓库根目录执行，已经在 2026-12-01 实跑通过（证据见 §7）。

---

## 1. 角色分工（和原来 GitLab CI + ArgoCD 的区别）

| 环节 | 谁做 | 说明 |
| --- | --- | --- |
| 源码托管 / 分支 | GitLab | `http://192.168.200.12/root/demo-maven.git`，`main` 为主干 |
| 拉码 | Jenkins（`gitCheckout`） | 用 Jenkins 凭据 `gitlab-pat`，走 GitLab PAT |
| 编译 + 单测 + 打包 | Jenkins（`mavenPackage`） | Maven 3.9.9 装在 Jenkins PVC 的 `tools/` 下，顺便产出 jacoco 覆盖率报告 |
| **静态扫描 + 质量门禁** | **Jenkins（`sonarScan`）→ SonarQube** | `http://192.168.200.12:30091`，凭据 `sonar-token`；**门禁不过就不推镜像** |
| 构建镜像 | Jenkins（`buildAndPushImage`） | **Kaniko 按仓库内 Dockerfile 构建**，不需要 docker daemon / privileged |
| 推镜像 | Jenkins → Harbor | `apps` 项目，robot `harbor-jenkins-ci`（pull+push） |
| 制品留痕 | Jenkins → Artifactory | jar + sha256 + build-info.json |
| **部署** | **Jenkins → kubectl** | SA `jenkins-deployer` 直连 API Server，**不经 ArgoCD** |
| 环境选择 | Jenkins 构建参数 | `ENVIRONMENT` 下拉：`dev / test / prod` |
| 生产卡点 | Jenkins `input` | 30 分钟无人审批自动失败 |

> ArgoCD 现在管的 `demo-nginx`（`deploy/overlays/*`，仓库 `cicd-demo`）和本流水线部署的 `maven-demo` 是**不同对象**，同处 `dev-app/test-app/prod-app` 不会互相覆盖。后续若要让 ArgoCD 只做只读面板，把对应 Application 的 `automated` 去掉即可，本方案不依赖它。

---

## 2. 环境与命名空间映射（硬编码，不接受自由输入）

| 参数值 | 命名空间 | 副本数 | 审批 | 分支限制 |
| --- | --- | --- | --- | --- |
| `dev` | `dev-app` | 1 | 无 | 任意 |
| `test` | `test-app` | 1 | 无 | 任意 |
| `prod` | `prod-app` | 2 | **必须人工点「批准发布」** | **只允许 main** |

映射写死在共享库 `deployService.groovy` 的 `envMap` 里：传错值直接报错，避免"手滑把测试包打到生产"。

---

## 3. 一次性前置（已在本集群做过，换集群时照做）

### 3.1 Jenkins 获得"能部署但只能部署这三个环境"的权限

```bash
kubectl apply -f manifests/jenkins/30-deploy-rbac.yaml
```

预期输出：

```
serviceaccount/jenkins-deployer created
role.rbac.authorization.k8s.io/ci-deployer created
rolebinding.rbac.authorization.k8s.io/jenkins-deployer created
（重复三次，分别落在 dev-app / test-app / prod-app）
```

### 3.2 Jenkins Pod 带 SA + kubectl 二进制

`manifests/jenkins/10-deployment.yaml` 里加了两处：

```yaml
spec:
  template:
    spec:
      serviceAccountName: jenkins-deployer      # 靠 in-cluster token 认证
      containers:
        - name: jenkins
          volumeMounts:
            - name: kubectl
              mountPath: /usr/local/bin/kubectl
              readOnly: true
      volumes:
        - name: kubectl
          hostPath:
            path: /usr/bin/kubectl              # 宿主自带的 kubectl v1.32.13
            type: File
```

```bash
kubectl apply -f manifests/jenkins/10-deployment.yaml
kubectl -n jenkins rollout status deploy/jenkins --timeout=300s
```

判据（在 Jenkins Pod 里执行）：

```bash
POD=$(kubectl -n jenkins get pod -l app=jenkins -o jsonpath='{.items[0].metadata.name}')
kubectl -n jenkins exec "$POD" -- kubectl version --client --output=yaml | head -3
kubectl -n jenkins exec "$POD" -- kubectl auth whoami
```

预期：`Username  system:serviceaccount:jenkins:jenkins-deployer`。

**越权自检**（必须被拒，否则说明权限给大了）：

```bash
kubectl -n jenkins exec "$POD" -- kubectl -n default get deploy
# Error from server (Forbidden): ... cannot list resource "deployments" ... in the namespace "default"
```

### 3.3 三个环境能拉 Harbor 私有镜像

```bash
for ns in dev-app test-app prod-app; do
  kubectl -n jenkins get secret harbor-regcred -o yaml \
    | sed -e "s/namespace: jenkins/namespace: $ns/" \
          -e '/resourceVersion:/d' -e '/uid:/d' -e '/creationTimestamp:/d' \
    | kubectl apply -f -
done
```

`deploy/deployment.yaml` 里引用了 `imagePullSecrets: harbor-regcred`，缺了会 `ErrImagePull`。

---

## 4. 流水线怎么用

### 4.1 在 Jenkins UI 上跑

1. 打开 `http://192.168.200.12:30088/job/maven-demo-pipeline/`
2. **Build with Parameters**：
   - `ENVIRONMENT`：`dev` / `test` / `prod`（默认 dev）
   - `DEPLOY`：勾选=构建完直接部署；取消=只构建推镜像（复现构建、预发镜像用）
   - 镜像 tag 不让人填：拉码后取 commit，版本 `1.0.<BUILD_NUMBER>-<commit 前 12 位>`，既单调递增又能直接对上 Git 提交
   - `SKIP_SONAR`：默认不勾；只有"紧急回滚、重发老 tag"才勾（勾了等于放弃这道门禁）
3. `prod` 会停在 `⑦ 生产审批`，页面上出现 **「批准发布 / Abort」**，点批准才继续。

### 4.2 用 API 触发（脚本 / 其他系统集成）

```bash
BASE=http://192.168.200.12:30088
JOB=$BASE/job/maven-demo-pipeline

# 1) 拿 crumb + 会话 cookie（Jenkins 开了 CSRF，必须同一个会话）
curl -s -c /tmp/jk.cookie -u "$JENKINS_USER:$JENKINS_PASS" "$BASE/crumbIssuer/api/json" \
  | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d["crumbRequestField"]+": "+d["crumb"])' > /tmp/jk.crumb

# 2) 触发（注意：任务已有参数后，必须用 buildWithParameters，用 /build 会 400）
curl -s -b /tmp/jk.cookie -u "$JENKINS_USER:$JENKINS_PASS" \
  -H "$(cat /tmp/jk.crumb)" \
  -X POST "$JOB/buildWithParameters?ENVIRONMENT=dev&DEPLOY=true" -w '%{http_code}\n'
# 预期 201
```

> 生产用 API 触发时，构建会停在审批节点（`ABORTED`/`SUCCESS` 都不会出现，`building=true` 一直挂着），需要人在 UI 点批准，或调用 `input` 的 `proceed`。**这是设计意图，不是故障。**

---

## 5. 流水线各段做了什么

| 段 | 实现 | 失败会怎样 |
| --- | --- | --- |
| ① 参数校验 | 校验环境合法性 + prod 分支必须是 main | 直接 `error`，不浪费构建时间 |
| ② 代码拉取 | `gitCheckout`（浅克隆 depth=1） | 拉不到即失败 |
| ③ Maven 打包 | `mvn -B -ntp clean package` + 单测 + jacoco 覆盖率报告 | 单测红/编译错即失败 |
| ④ Sonar 扫描 + 质量门禁 | `sonarScan`：`mvn compile sonar:sonar` 后主动查 `/api/qualitygates/project_status` | 门禁 `ERROR` 即失败，**拦在推镜像之前** |
| ⑤ 构建并推镜像 | Kaniko 在 `kaniko` 容器里按 `Dockerfile` 构建（`--context=dir://$WORKSPACE`） | 构建或推送失败即失败；推完读 manifest，`200` 才算过（扫描中为 `412`，不误判） |
| ⑥ 发布制品 | jar + sha256 + build-info 推 Artifactory，并回读校验 | 回读无 `downloadUri` 即失败 |
| ⑦ 生产审批 | `input`（仅 prod 且 DEPLOY=true） | 30 分钟不点即失败 |
| ⑧ 部署 | `deployService`：apply Service → 渲染 apply Deployment → 等 rollout → 冒烟 | rollout 超时或 `/healthz!=200` 即失败，并打印 Pod 列表 |

部署段的等价手命令（出错时人工复现用）：

```bash
NS=dev-app IMAGE=192.168.200.12:30090/apps/maven-demo:1.0.13
kubectl -n $NS apply -f deploy/service.yaml
sed -e "s|__IMAGE__|$IMAGE|g" -e "s|__REPLICAS__|1|g" -e "s|__ENV__|dev|g" \
  deploy/deployment.yaml | kubectl -n $NS apply -f -
kubectl -n $NS rollout status deploy/maven-demo --timeout=240s
kubectl -n $NS get pods -l app=maven-demo -o wide
curl -s http://maven-demo.$NS.svc.cluster.local:8080/healthz   # ok
```

### 5.1 Sonar 段是怎么接的（为什么不只是"跑个 scanner"）

| 环节 | 具体做法 | 为什么这样 |
| --- | --- | --- |
| 扫描入口 | `mvn compile sonar-maven-plugin:5.1.0.4751:sonar` | Jenkins 是纯 K8s Pod，没有 sonar-scanner 二进制；走 Maven 插件最省事，Java 扫描也需要 `target/classes` |
| 令牌 | Jenkins 凭据 `sonar-token`（`withCredentials` 注入 `SONAR_TOKEN`） | Sonar 开了 `sonar.forceAuthentication=true`，令牌当用户名、密码留空：`curl -u "$SONAR_TOKEN:"` |
| 门禁判定 | 扫完主动 `GET /api/qualitygates/project_status?projectKey=maven-demo` | scanner 退出码永远 0，只看它等于没门禁 |
| 失败策略 | 返回 `"status":"ERROR"` → `error()` 直接失败，位置在推镜像之前 | 不让坏代码进 Harbor，也不浪费推送与部署的时间 |
| 覆盖率 | pom 挂 `jacoco-maven-plugin`（prepare-agent + report），`sonarScan` 传 `-Dsonar.coverage.jacoco.xmlReportPaths=target/site/jacoco/jacoco.xml` | 不接覆盖率，只要有新代码行，`new_coverage` 就是 0% 而门禁必红（`#19` 就是这么红的） |
| 跳过开关 | 参数 `SKIP_SONAR=true` | 只给"紧急回滚、重发老 tag"这种场景用，默认 false |

手工查门禁（排障用，等价于流水线里那一步）：

```bash
# 从 .env 取 SONAR_CI_TOKEN（读时记得 .Trim()，CRLF 会让 URL 解析失败）
TOKEN=$(grep -E '^SONAR_CI_TOKEN=' .env | cut -d= -f2- | tr -d '\r\n')
curl -sS -u "$TOKEN:" \
  'http://192.168.200.12:30091/api/qualitygates/project_status?projectKey=maven-demo'
# 期望：,"status":"OK"；红的时候是 "status":"ERROR" 并列出哪条条件超标
```

---

## 6. 应用侧改动（为什么要动 `App.java`）

原来的 `demo-maven` 是"跑一次 CLI 就退出"的程序，没法当服务部署。加了两个分支行为（**不设 `HTTP_PORT` 时行为完全不变，原单测 4 条全过**）：

- `HTTP_PORT>0` → 起 `com.sun.net.httpserver`，常驻；
- `GET /healthz` → `200 ok`（readiness/liveness 探针用）；
- `GET /` → `{"app":"maven-demo","version":"<tag>","env":"<dev|test|prod>","total":71.09}`。

`version` 由 Dockerfile 的 `ARG APP_VERSION`（Kaniko `--build-arg`）注入，`env` 由清单注入 `DEPLOY_ENV`。这样**一条 curl 就能证明"哪套环境跑的是哪个版本"**，而不是靠看 Pod 名猜。

为了过 Sonar 门禁，同一次改动里还做了三件相关的事（都等价于"让代码可测、可判"）：

| 改动 | 目的 |
| --- | --- |
| `System.out` → `java.util.logging.Logger`（S106） | 消除阻塞项；容器里 stdout 仍能进 `kubectl logs` |
| `"unknown"` 抽成常量 `UNKNOWN`（S1192） | 消除重复字面量，顺带避免拼接时写错 |
| `start(int port)` 抽成**实例方法**，`main` 里 `app.start(port)` | 单测才能在随机端口 `start(0)` 真打 HTTP，否则整段服务代码覆盖率 0、门禁必红 |
| pom 加 `jacoco-maven-plugin`，新增 `AppHttpTest` | 门禁的 `new_coverage` 才有数据；`AppHttpTest` 覆盖 `/healthz`、`/`、端口解析、CLI 分支 |

---

## 7. 实测证据（2026-12-01）

### 7.1 dev / test 各跑一次，成功

| 构建 | 参数 | 结果 | 镜像 tag | 部署后 `/` 响应 |
| --- | --- | --- | --- | --- |
| `#13` | `ENVIRONMENT=dev` | `SUCCESS` | `1.0.13` | `{"app":"maven-demo","version":"1.0.13","env":"dev","total":71.09}` |
| `#14` | `ENVIRONMENT=test` | `SUCCESS` | `1.0.14` | `{"app":"maven-demo","version":"1.0.14","env":"test","total":71.09}` |
| `#18` | `ENVIRONMENT=dev`（首次带 Sonar 门禁） | `SUCCESS` | `1.0.18` | `{"app":"maven-demo","version":"1.0.18","env":"dev","total":71.09}` |
| `#22` | `ENVIRONMENT=dev`（门禁红→修完回绿） | `SUCCESS` | `1.0.22` | `{"app":"maven-demo","version":"1.0.22","env":"dev","total":71.09}` |

集群侧核对：

```bash
kubectl -n dev-app get deploy maven-demo -o wide
# maven-demo  1/1  1  1  ... 192.168.200.12:30090/apps/maven-demo:1.0.13
kubectl -n test-app get deploy maven-demo -o wide
# maven-demo  1/1  1  1  ... 192.168.200.12:30090/apps/maven-demo:1.0.14
```

构建日志里的关键几行（`#12`，同样是 dev）：

```
环境=dev 版本=1.0.12 分支=main 部署=true
manifest_http=200
[deployService] 环境=dev 命名空间=dev-app 副本=1 镜像=192.168.200.12:30090/apps/maven-demo:1.0.12
1 desired / 1 ready
[deployService] /healthz HTTP=200
[deployService] / 响应: {"app":"maven-demo","version":"1.0.12","env":"dev","total":71.09}
```

### 7.2 prod 卡点真的会停

`#17`：`ENVIRONMENT=prod` → 走完 ①~⑥（镜像已推 `1.0.17`）→

```
[Pipeline] { (⑦ 生产审批)
批准发布 or Abort
```

构建保持 `building=true`，`prod-app` 里没有任何新 Pod，直到有人点批准。（本次验证后主动 `Abort`，prod 保持未部署状态，等真人审批。）

> **2026-12-01 升级**：⑦ 不再是裸 `input`，改为共享库 `productionApproval`：先发 HTML 审批邮件（应用/版本/分支+提交/镜像/制品/构建号/发起人/目标环境），邮件按钮跳 `${BUILD_URL}input/`（必须登录 Jenkins），`input` 限 `submitter: platform-admins`、等待 240 分钟，流水线全局 timeout 8 小时；批准/驳回/超时各补发一封结果邮件。实测见 §7.2.1。

### 7.2.1 生产审批与触发链路的完整实测（#52 / #55）

| 构建 | 触发方式 | 关键日志 | 结果 |
| --- | --- | --- | --- |
| `#52` | push tag `v1.0.50` | `gitlabActionType=TAG_PUSH`、`gitlabBranch=refs/tags/v1.0.50`、`tag=true 环境=prod 部署=true` | 邮件发送成功 → 停在 `input` → 驳回 → `ERROR: 生产发布未获批准：管理员驳回`、FAILURE、补发终止邮件 |
| `#55` | push `main` | `触发=GitLab push（自动） 分支=main tag=false 环境=prod 部署=true` | 邮件发出 → 批准 → `[productionApproval] 已由 breakglass 批准，继续部署` → `deployService 环境=prod 命名空间=prod-app 副本=2` → `/healthz HTTP=200` → `{"app":"maven-demo","version":"1.0.55-…","env":"prod"}` → SUCCESS |

审批的脚本化提交（仅回归验证用）：`POST /job/<job>/<n>/input/<id>/submit` 必须同时带 `json={"parameter":[]}` 和 `proceed=批准发布`，只带后者会 400 `This page expects a form submission but had only {proceed=[...]}`。

### 7.3 权限边界

```
kubectl -n jenkins exec jenkins-xxx -- kubectl -n default get deploy
Error from server (Forbidden): ... cannot list resource "deployments" ... namespace "default"
```

### 7.4 Sonar 质量门禁：先绿、再红、修完回绿

| 构建 | 做法 | 结果 | 门禁返回 |
| --- | --- | --- | --- |
| `#18` | ④ 刚接进主流水线 | `SUCCESS` | `status=OK`，`new_violations=0`，随后正常推 `1.0.18` 并部署 dev |
| `#19` | 故意在主分支加一个类：未使用私有字段 + 空 `catch` | `FAILURE` | `status=ERROR`，`new_violations=2`、`new_coverage=0.0`，**停在 ④，⑤ 推镜像没执行** |
| `#20` | revert 那个类后重跑（还没修 `App.java`） | `FAILURE` | `new_violations` 仍是 2 —— 扫出的是 `App.java` 里原有的 `System.out`（S106）与重复字面量（S1192），Sonar 第一次分析才建立 issue，所以算"新增" |
| `#21` | 修 `App.java`（改用 `Logger`、抽常量）+ pom 加 jacoco，但 `main` 里静态调了实例方法 | `FAILURE` | 编译阶段就挂：`non-static method start(int) cannot be referenced from a static context` |
| `#22` | 改成 `app.start(port)` 后重跑 | `SUCCESS` | `status=OK`，`new_violations=0`，镜像 `1.0.22` 推成功，`dev-app` 1/1 ready，`/` 返回 `version=1.0.22 env=dev` |

`#19` 的原始返回（节选）：

```
[sonarScan] {"projectStatus":{"status":"ERROR","conditions":[
  {"status":"ERROR","metricKey":"new_coverage","actualValue":"0.0","errorThreshold":"80"},
  {"status":"OK","metricKey":"new_duplicated_lines_density","actualValue":"0.0"},
  {"status":"ERROR","metricKey":"new_violations","actualValue":"2","errorThreshold":"0"}]}}
ERROR: [sonarScan] 质量门禁未通过（status=ERROR）
Finished: FAILURE
```

这条链说明门禁不是装饰：`scanner` 自己的退出码永远是 0（日志里一直是 `SonarScanner Engine completed successfully`），真正拦人的是随后那次 `/api/qualitygates/project_status` 查询。所以 `sonarScan` 里必须**主动查门禁**，不能只看 Maven 是否成功。

代码修完后的 `#22`：

```
[sonarScan] {"projectStatus":{"status":"OK","conditions":[
  {"status":"OK","metricKey":"new_violations","actualValue":"0","errorThreshold":"0"}]}}
[sonarScan] 质量门禁 OK
...
1 desired / 1 ready
[deployService] / 响应: {"app":"maven-demo","version":"1.0.22","env":"dev","total":71.09}
Finished: SUCCESS
```

---

## 8. 报错对照表（都是本轮实际踩到的）

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 构建日志 `curl: (35) TLS connect error ... wrong version number`，`manifest_http=000` | Harbor `30090` 是**明文** registry（NodePort→8080），库里校验用了 `https://` | 库里改成 `http://${host}/v2/...`（已修，commit `fix(lib): Harbor manifest 校验走 HTTP`）；Jib 本身会自动降级，不受影响 |
| `ERROR: 生产部署只允许 main 分支，当前分支=null` | 普通 Pipeline 任务（非 Multibranch）没有 `BRANCH_NAME`，只有 `GIT_BRANCH=origin/main` | Jenkinsfile 改为 `env.BRANCH_NAME ?: env.GIT_BRANCH`，再 `replaceFirst('^origin/','')` |
| API 触发返回 `400` | 任务已有参数，调 `/build` 被拒 | 用 `/buildWithParameters?ENVIRONMENT=...&DEPLOY=true` |
| API 触发 `403 No valid crumb` | crumb 与 cookie 不是同一会话 | 先 `curl -c cookie` 再带上 `-b cookie` + `Jenkins-Crumb` |
| `kubectl: command not found`（Pod 内） | 镜像里没有 kubectl | 宿主 `/usr/bin/kubectl` hostPath 挂到 `/usr/local/bin/kubectl` |
| `Error from server (Forbidden)` | Pod 用的还是 `default` SA | Deployment 加 `serviceAccountName: jenkins-deployer` 并 `rollout restart`（换 SA 必须重建 Pod） |
| `ErrImagePull` / `401 Unauthorized` | 目标命名空间没有 `harbor-regcred` | 见 §3.3 复制 Secret |
| `/` 返回的 `version` 一直是 `1.0.0` | 旧实现里 pom 的 `APP_VERSION=${project.version}` 固定 1.0.0 | 当前由 Dockerfile `ARG APP_VERSION` + Kaniko `--build-arg` 注入（已修） |
| Kaniko `error checking push permissions ... UNAUTHORIZED` | 没设 `DOCKER_CONFIG`，去 `$HOME/.docker` 找凭据 | `export DOCKER_CONFIG=/kaniko/.docker` 后再写 `config.json` |
| 部署后 `CrashLoopBackOff`，日志 `no main manifest attribute` | 裸 jar 没有 `Main-Class`（Jib 时代由 Jib 写） | `maven-jar-plugin` manifest 写 `com.corp.demo.App` |
| Kaniko 构建中 Pod `Evicted: low on ephemeral-storage` | 节点根盘剩余低于 kubelet 驱逐阈值，解包基础镜像触发 | 构建前确保 ≥12G 可用；清理闲置 podman 镜像 |
| 部署段 `rollout status` 卡住 | 镜像起不来（探针失败/端口错） | `kubectl -n $NS logs deploy/maven-demo --tail=50`；`deployService` 已自动打印 Pod 列表 |
| `ERROR: [sonarScan] 质量门禁未通过（status=ERROR）：...new_violations actualValue=2` | 新代码里有 Sonar 规则命中（本次是 `App.java` 的 `System.out`×2 与重复字面量×3） | 改代码（`Logger` + 常量）后重跑；急着回滚才用 `SKIP_SONAR=true` |
| 门禁条件 `new_coverage` `actualValue=0.0 < 80` 必红 | pom 没接 jacoco，Sonar 拿不到覆盖率 | 已加 `jacoco-maven-plugin` + `sonar.coverage.jacoco.xmlReportPaths` |
| `non-static method start(int) cannot be referenced from a static context` | `main` 里直接调了实例方法 | 改成 `app.start(port)`（`start` 用实例方法是为了让单测能起在随机端口） |
| `[sonarScan] 质量门禁查询失败，返回内容不是预期 JSON` | 令牌错或 `SONAR_URL` 带换行 / 指向 443 | 核对 `.env` 读取是否 `.Trim()`，确认走 `http://:30091` |

---

## 9. 回滚

三种粒度，都很快：

```bash
# ① 回滚到历史镜像（不改代码）：kubectl set image 指回旧 tag，如 1.0.13
# ② 直接回滚 Deployment（kubectl 记着 revisionHistoryLimit=5）
kubectl -n prod-app rollout undo deploy/maven-demo
kubectl -n prod-app rollout status deploy/maven-demo
# ③ 缩容止损（生产出问题先摘流量）
kubectl -n prod-app scale deploy/maven-demo --replicas=0
```

判据：回滚后 `kubectl -n $NS get deploy maven-demo -o jsonpath='{.spec.template.spec.containers[0].image}'` 是上一个 tag，且 `/` 响应里的 `version` 跟着变。

---

## 10. 待办 / 可增强

1. **Sonar 门禁已并入主流水线**（④，`#18`/`#22` 绿、`#19` 红实测）；下一步是把独立任务 `maven-sonar-gate` 下线或改成"只跑报表不拦"，避免同一套检查跑两遍。
2. **门禁条件收敛**：现在靠 `sonarScan` 主动查 `project_status`；若改走插件模式（`waitForQualityGate` + webhook 回调），要保证 Jenkins 能收到 Sonar 的回调地址。
2. **审批人白名单**：~~给 `input` 加 `submitter: 'ops-leads'`~~ **已完成**：`productionApproval` 固定 `submitter: platform-admins`，并配套 HTML 审批邮件（`${BUILD_URL}input/` 跳转，需登录）。
3. **prod 部署后自动通知**：已有钉钉桥（`43-dingtalk-bridge.yaml`），可接 Jenkins 的 webhook。
4. **多副本滚动策略**：prod 是 2 副本，可以加 `maxUnavailable: 0 / maxSurge: 1` 做真滚动，避免同时重启。
5. **deploy 清单与代码同仓**（当前就是 `deploy/` 在应用仓库），若改回"清单集中仓"，把 `deployService` 的 `manifestDir` 指过去即可。
6. **审批收件人**：当前写死 `1021968831@qq.com`（实验室唯一可真实收信邮箱），生产应换企业邮件组，改 Jenkinsfile `PROD_APPROVER_EMAILS` 一行即可。

---

## 11. 相关文件

```
manifests/jenkins/30-deploy-rbac.yaml          # SA + 三环境 Role/RoleBinding（新）
manifests/jenkins/10-deployment.yaml           # + serviceAccountName + kubectl hostPath（改）
jenkins-pipeline/shared-library/vars/deployService.groovy   # 按环境部署 + 冒烟（已推 jenkins-shared-library）
jenkins-pipeline/shared-library/vars/sonarScan.groovy        # 扫描 + 门禁 + jacoco 报告路径（已推）
jenkins-pipeline/demo-maven/Jenkinsfile         # 参数化流水线模板（与 demo-maven 仓库同步）
```

应用仓库（GitLab `root/demo-maven`）：

```
Jenkinsfile                  # 参数：ENVIRONMENT / DEPLOY / SKIP_SONAR（tag 自动取自 git）
deploy/deployment.yaml       # __IMAGE__ / __REPLICAS__ / __ENV__ 占位
deploy/service.yaml
pom.xml                      # + jacoco-maven-plugin（覆盖率报告给 Sonar 用）
src/main/java/com/corp/demo/App.java   # 加 HTTP_PORT 服务模式 + /healthz；Logger/常量过 Sonar
src/test/java/com/corp/demo/AppHttpTest.java  # 真起随机端口打 /healthz、/、port 解析
```

