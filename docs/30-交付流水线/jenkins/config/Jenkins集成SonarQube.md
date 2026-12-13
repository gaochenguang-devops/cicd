---
title: Jenkins 集成 SonarQube：傻瓜式接入手册
service: jenkins
type: config
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-11-30
---

# Jenkins 集成 SonarQube：傻瓜式接入手册

> 目标：把 **Jenkins** 的流水线接到 **SonarQube**，做到三件事——**扫描能出结果、质量门禁能拦住、拦不住能查清**。
> 全部命令在 `192.168.200.12` 上执行，输出都是 2026-11-30 现场抄下来的，不是示意。
> 相关：GitLab CI 侧的同类接入见 `docs/02-流水线与交付/Sonar与Artifactory.md`；本文只讲 Jenkins 这一侧。

---

## 0. 五分钟速查

| 我要做的事 | 怎么做 | 成功判据 |
|---|---|---|
| 看 Jenkins 有没有 SonarQube 服务配置 | `kubectl -n jenkins exec <pod> -- cat /var/jenkins_home/hudson.plugins.sonar.SonarGlobalConfiguration.xml` | `<installations>` 里有 `<name>SonarQube</name>` |
| 看 SonarQube 有没有回调 Jenkins | 查 webhook 投递记录（见 3.2） | `success:true, httpStatus:200` |
| 跑一次带门禁的构建 | Jenkins 里构建 `maven-sonar-gate` | 控制台出现 `Quality gate is 'OK'` + `Finished: SUCCESS` |
| 验证门禁真能拦 | 埋一段坏代码再构建 | `Quality gate is 'ERROR'` + `Pipeline aborted due to quality gate failure` |
| 门禁拦了但不知道为啥 | `curl .../api/qualitygates/project_status?projectKey=<key>` | `conditions` 里哪条 `status=ERROR` 就是原因 |

**关键路径（记住这三个名字就不会迷路）**

| 东西 | 值 |
|---|---|
| Jenkins | `https://jenkins.corp.local`（ns `jenkins`，NodePort 30088，PVC `jenkins-home`） |
| SonarQube | 外部 `https://sonar.corp.local`；**集群内** `http://sonarqube.sonar.svc.cluster.local:9000`（Jenkins 用它） |
| Jenkins 里的 Sonar 安装名 | **`SonarQube`**（`withSonarQubeEnv('SonarQube')` 里必须一字不差） |
| Jenkins 凭据 ID | `sonar-token`（Secret `jenkins-casc-secrets` 的 `SONAR_TOKEN` 注入） |
| SonarQube 回调地址 | `http://jenkins.jenkins.svc.cluster.local/sonarqube-webhook/`（**不是** `/sonar-webhook/`） |
| 演示任务 | `maven-sonar-gate`，读仓库 `root/demo-maven` 的 `Jenkinsfile-sonar` |
| 演示项目 key | `maven-demo-jenkins`（和 GitLab CI 用的 `maven-demo` 分开，互不打扰） |

---

## 1. 先搞清链路（三处配置，缺一处就断）

```
开发者 push → Jenkins 拉代码 → mvn clean verify（编译+单测）
                                   │
                                   ▼
                    withSonarQubeEnv('SonarQube')
                     └─ 注入 SONAR_HOST_URL / SONAR_AUTH_TOKEN（令牌不落进 Jenkinsfile）
                     └─ mvn sonar-maven-plugin:sonar  → SonarQube 接收分析
                                   │
                                   ▼  分析完成
                    SonarQube 处理队列（CE）→ 生成 report-task.txt
                                   │
                                   ▼  回调（webhook）
                    http://jenkins.jenkins.svc.cluster.local/sonarqube-webhook/
                                   │
                                   ▼
                    waitForQualityGate abortPipeline:true
                     ├─ OK      → 继续后续 stage（打包/推镜像）
                     └─ ERROR   → 直接 abort，构建红
```

三处配置各管一段，**任何一处没配，表现都不一样**：

| 缺哪一处 | 你会看到 |
|---|---|
| 缺 Jenkins 的 Sonar 服务配置（installations 为空） | `withSonarQubeEnv` 报 `No such property`/找不到 installation，或令牌为空导致 401 |
| 缺 SonarQube 的 webhook | 扫完卡在 `waitForQualityGate`，5 分钟超时后 `Quality Gate canceled` |
| `Jenkinsfile` 里漏了 `waitForQualityGate` | 构建永远是绿的——门禁形同虚设（这是最常见的"假集成"） |

> 另一条常见做法是"在 Jenkinsfile 里 `curl` 调 Sonar API 查门禁"，能跑通但**别用**：令牌要写进脚本、拿不到 `report-task.txt` 关联、状态判定得自己写。插件方式把这三件事都包了。

---

## 2. 三处配置（照着改，逐条验）

### 2.1 Jenkins 侧：告诉它"SonarQube 在哪、用哪个令牌"

这台 Jenkins 是 **JCasC 驱动**的（`ConfigMap/jenkins-casc` 挂到 `/var/jenkins_home/casc`，只读），所以**不要**在 UI 里点着改——重启就没了。做法是改 ConfigMap：

```bash
# 1) 备份（出问题直接回滚）
mkdir -p /data/gitops/backup
kubectl -n jenkins get cm jenkins-casc -o yaml > /data/gitops/backup/jenkins-casc-$(date +%Y%m%d-%H%M).yaml
```

在 `jenkins.yaml` 的 `unclassified:` 下面加这一段（**缩进两格，位置在 `unclassified:` 直属子键**）：

```yaml
unclassified:
  sonarGlobalConfiguration:
    buildWrapperEnabled: false
    installations:
      - name: "SonarQube"
        serverUrl: "http://sonarqube.sonar.svc.cluster.local:9000"
        credentialsId: "sonar-token"
```

`serverUrl` 为什么用集群内地址：Jenkins 去调 Sonar API 时**不会**校验证书，写 `https://sonar.corp.local` 会因自签证书握手失败；而 Sonar 的 `sonar.core.serverBaseURL=https://sonar.corp.local` 已经设好，**报告里点回 Sonar 的链接仍然是外部域名**，两边都不吃亏。

落地并验证：

```bash
kubectl -n jenkins rollout restart deploy/jenkins
# 等 READY=true（实测约 50-60 秒）
kubectl -n jenkins get pods

POD=$(kubectl -n jenkins get pods -o name | grep jenkins | head -1)
kubectl -n jenkins exec $POD -- cat /var/jenkins_home/hudson.plugins.sonar.SonarGlobalConfiguration.xml
```

**预期输出**（这就是配好了）：

```xml
<hudson.plugins.sonar.SonarGlobalConfiguration plugin="sonar@2.19.1">
  <installations>
    <hudson.plugins.sonar.SonarInstallation>
      <name>SonarQube</name>
      <serverUrl>http://sonarqube.sonar.svc.cluster.local:9000</serverUrl>
      <credentialsId>sonar-token</credentialsId>
    </hudson.plugins.sonar.SonarInstallation>
  </installations>
```

> JCasC 写错会**直接起不来**（Pod 一直 `CrashLoopBackOff`）。所以先备份，改完看 `kubectl -n jenkins logs <pod> | grep -i casc`，没有 `ERROR` 再往下走。

### 2.2 SonarQube 侧：让它"分析完叫一声 Jenkins"

```bash
POD=$(kubectl -n jenkins get pods -o name | grep jenkins | head -1)
TOK=$(kubectl -n jenkins exec $POD -- sh -c 'echo $SONAR_TOKEN' | tr -d '\r')

# 建（已存在就跳过；update 时需要同时带 name）
curl -sk -X POST -H "Authorization: Bearer $TOK" \
  "https://sonar.corp.local/api/webhooks/create" \
  --data-urlencode "name=jenkins-quality-gate" \
  --data-urlencode "url=http://jenkins.jenkins.svc.cluster.local/sonarqube-webhook/"

# 查
curl -sk -H "Authorization: Bearer $TOK" "https://sonar.corp.local/api/webhooks/list"
```

**预期输出**：

```json
{"webhooks":[{"key":"14ab5407-...","name":"jenkins-quality-gate",
 "url":"http://jenkins.jenkins.svc.cluster.local/sonarqube-webhook/","hasSecret":false}]}
```

两个坑，各用一句话说清：

1. **路径必须是 `/sonarqube-webhook/`**。插件文档里的 `/sonar-webhook/` 在这套组合（sonar 插件 2.19.1 + CSRF 开启）下会返回 `403 No valid crumb was included in the request`，webhook 永远失败；换路径后手工 POST 会返回 `400 Invalid JSON Payload`——**400 才是"路径对了"的信号**（因为手工发的 body 是空的）。
2. **用集群内 Service 域名**，不要写 `https://jenkins.corp.local`：SonarQube 的 Java HTTP 客户端不认自签证书，而且外部域名是 nginx 的 301 → HTTPS，POST 会被重定向打断。Sonar 和 Jenkins 都在同一个集群里，`jenkins.jenkins.svc.cluster.local` 直连 80 端口最稳（实测 `200`）。

### 2.3 Jenkinsfile 侧：把扫描和门禁串起来

仓库里放 `Jenkinsfile-sonar`（`root/demo-maven` 已提交），核心只有两段：

```groovy
stage('③ SonarQube 扫描') {
    steps {
        withSonarQubeEnv('SonarQube') {           // ← 名字必须和 2.1 里的 name 一致
            sh 'mvn -B -ntp ' +
               'org.sonarsource.scanner.maven:sonar-maven-plugin:5.9.0.7382:sonar ' +
               "-Dsonar.projectKey=${env.SONAR_PROJECT_KEY} " +
               "-Dsonar.sources=src/main/java -Dsonar.tests=src/test/java"
            // SONAR_HOST_URL / SONAR_AUTH_TOKEN 由插件注入，脚本里一个密码都不出现
        }
    }
}

stage('④ 质量门禁') {
    steps {
        timeout(time: 5, unit: 'MINUTES') {
            waitForQualityGate abortPipeline: true   // ← 少了这行就是"假集成"
        }
    }
}
```

三个必须注意的点：

- **插件坐标要写全**：`sonar:sonar` 这种前缀写法会报 `No plugin found for prefix 'sonar'`，因为 `org.sonarsource.scanner.maven` 不在 Maven 默认 pluginGroups 里。要么写全限定坐标（推荐），要么在 `settings.xml` 加 `<pluginGroups>`。
- **别在 `-D` 值里带空格**：`-Dsonar.projectName=maven-demo (Jenkins)` 会被 shell 分词，后半截变成 Maven goal，直接报错。
- **扫描前先 `mvn clean verify`**：只跑 sonar 不编译，Sonar 只能做纯文本规则，Java 语义规则（bug/坏味道）全都出不来。

---

## 3. 验证：一次绿、一次红、再回绿（这三段就是验收）

### 3.1 绿：正常代码应该一路通过

触发方式（无 SSO 账号时用 breakglass + crumb）：

```bash
POD=$(kubectl -n jenkins get pods -o name | grep jenkins | head -1)
BP=$(kubectl -n jenkins exec $POD -- sh -c 'echo $BREAKGLASS_PASS' | tr -d '\r')
J=https://jenkins.corp.local
CJ=/tmp/jk_cookie; rm -f $CJ
CR=$(curl -sk -u "breakglass:$BP" -c $CJ "$J/crumbIssuer/api/json")
CSRF=$(echo "$CR" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["crumbRequestField"]+":"+d["crumb"])')
curl -sk -u "breakglass:$BP" -b $CJ -H "$CSRF" -X POST "$J/job/maven-sonar-gate/build"
# 201 = 已排进队列
```

看日志（`tail` 就够，不用整屏）：

```bash
curl -sk -u "breakglass:$BP" "$J/job/maven-sonar-gate/lastBuild/consoleText" > /tmp/c.txt
sed -n '/③ SonarQube/,$p' /tmp/c.txt | tail -40
```

**预期（真实输出）**：

```
[Pipeline] withSonarQubeEnv
Injecting SonarQube environment variables using the configuration: SonarQube
...
[INFO] ANALYSIS SUCCESSFUL, you can find the results at: https://sonar.corp.local/dashboard?id=maven-demo-jenkins
[INFO] BUILD SUCCESS
[Pipeline] { (④ 质量门禁)
Checking status of SonarQube task '0bd7955b-...' on server 'SonarQube'
SonarQube task '0bd7955b-...' status is 'IN_PROGRESS'
SonarQube task '0bd7955b-...' status is 'SUCCESS'
SonarQube task '0bd7955b-...' completed. Quality gate is 'OK'
✅ 质量门禁通过，可以进入打包/推镜像阶段
Finished: SUCCESS
```

### 3.2 中间这跳（webhook）单独验一眼

不看这条，你不知道门禁是"真回调"还是"超时轮询"碰巧过的：

```bash
curl -sk -H "Authorization: Bearer $TOK" \
  "https://sonar.corp.local/api/webhooks/deliveries?webhook=14ab5407-0327-4386-aae3-545ce015bf3d"
```

**预期**：

```json
{"paging":{"pageIndex":1,"pageSize":10,"total":1},"deliveries":[
 {"id":"6b528660-...","componentKey":"maven-demo-jenkins",
  "ceTaskId":"0bd7955b-...","name":"jenkins-quality-gate",
  "url":"http://jenkins.jenkins.svc.cluster.local/sonarqube-webhook/",
  "at":"2026-11-30T08:18:06+0000","success":true,"httpStatus":200,"durationMs":78}]}
```

`success:true / httpStatus:200` = 回调通了；如果是 `403`，回 2.2 的坑 1。

### 3.3 红：埋坏代码，门禁必须把构建打断

演示用的坏代码（两处典型坏味道：未使用的私有字段 + 空 catch）：

```java
package com.corp.demo;

public class BadCode {
    private String unusedSecret = "changeme";   // S1068 未使用私有字段
    public int compute(int a) {
        try { return a / 0; }
        catch (Exception e) { }                  // S108/S2486 吞异常
        return a;
    }
}
```

提交到 `main` 并触发构建后，**预期（真实输出）**：

```
[Pipeline] { (④ 质量门禁)
Checking status of SonarQube task 'f858c95d-...' on server 'SonarQube'
SonarQube task 'f858c95d-...' status is 'PENDING'
SonarQube task 'f858c95d-...' status is 'SUCCESS'
SonarQube task 'f858c95d-...' completed. Quality gate is 'ERROR'
❌ 构建失败：看上面 ②/③ 的日志，或 ④ 的质量门禁结论
ERROR: Pipeline aborted due to quality gate failure: ERROR
Finished: FAILURE
```

Sonar 侧同时能给出"哪条条件挂了"，这就是排查入口：

```bash
curl -sk -H "Authorization: Bearer $TOK" \
  "https://sonar.corp.local/api/qualitygates/project_status?projectKey=maven-demo-jenkins"
```

```json
{"projectStatus":{"status":"ERROR","conditions":[
 {"status":"ERROR","metricKey":"new_bugs","comparator":"GT","errorThreshold":"0","actualValue":"1"},
 {"status":"ERROR","metricKey":"new_violations","comparator":"GT","errorThreshold":"0","actualValue":"2"},
 {"status":"OK","metricKey":"new_coverage","comparator":"LT","errorThreshold":"80","actualValue":"0.0"}]}}
```

> 注意 `new_coverage 0.0 < 80` 却是 `OK`：**没有覆盖率报告时 Sonar 不把覆盖率判为失败**。所以"没接 jacoco"不会把门禁拖红，但也等于没有覆盖率约束——想加上就补 jacoco 插件 + `-Dsonar.coverage.jacoco.xmlReportPaths`。

### 3.4 回绿：删掉坏代码，构建必须恢复

```bash
git rm src/main/java/com/corp/demo/BadCode.java && git commit -m "revert demo bad code" && git push
```

**预期（真实输出）**：

```
SonarQube task 'c0d57167-...' completed. Quality gate is 'OK'
✅ 质量门禁通过，可以进入打包/推镜像阶段
Finished: SUCCESS
```

到这里"能扫、能拦、能回"三件都验证完了。

---

## 4. 选哪个质量门（别用空门禁）

这台 SonarQube 上现有 4 个门，差别很大：

| 门 | 条件 | 能不能拦 |
|---|---|---|
| `test-quality`（默认） | **一条条件都没有** | 永远 OK，等于没门禁 |
| `cicd-gate` | `new_reliability_rating GT 3`、`new_security_rating GT 3`、`new_maintainability_rating GT 1` | 只有评级掉到 C/D 才拦，宽松 |
| `Sonar way`（内置） | `new_violations GT 0`、`new_coverage LT 80`、重复率等一整套 | 严格，新代码有 1 个 issue 就红 |
| `prod-gate`（本次新建，克隆自 Sonar way） | 同上 | 严格，用来演示"门禁真会拦" |

项目绑定门禁（换一个门不用改 Jenkinsfile）：

```bash
curl -sk -X POST -H "Authorization: Bearer $TOK" "https://sonar.corp.local/api/qualitygates/select" \
  --data-urlencode "gateName=cicd-gate" --data-urlencode "projectKey=maven-demo-jenkins"
```

本文验收用的是 `prod-gate`（红）→ 回落后切回 `cicd-gate`（绿）。**生产上给新项目定门禁时，`test-quality` 这种空门禁千万别当默认**——它让整条流水线的门禁环节变成装饰。

---

## 5. 报错对照表（都是这次真踩到的）

| 你看到 | 真实原因 | 怎么修 |
|---|---|---|
| `No plugin found for prefix 'sonar' in the current project` | `sonar-maven-plugin` 不在默认 pluginGroups | 写全坐标 `org.sonarsource.scanner.maven:sonar-maven-plugin:5.9.0.7382:sonar` |
| `403 No valid crumb was included in the request`（webhook POST） | 回调路径用了 `/sonar-webhook/`，该路径受 CSRF 保护 | 改成 `/sonarqube-webhook/` |
| `400 Invalid JSON Payload`（手工 POST webhook） | 路径对了，body 是空的 | 正常现象，真实告警由 Sonar 发，不用管 |
| `No such DSL method 'junit' found among steps` | 没装 junit 插件（init 容器插件清单里没有） | 删掉 `junit` 步骤，或把 `junit` 加进插件清单 |
| `WARN: Unable to locate 'report-task.txt' in the workspace` | 扫描根本没成功（上一条错误的连带现象） | 先修扫描，再谈门禁 |
| `-Dsonar.projectName=xxx (yyy)` 之后 Maven 报 `Unknown lifecycle phase` | 参数值带空格被 shell 分词 | 去掉空格，或整体用单引号包 |
| 卡在 `waitForQualityGate` 直到超时 | webhook 没配或路径错 | 按 3.2 看投递记录，`httpStatus` 是多少 |
| JCasC 改完 Pod `CrashLoopBackOff` | YAML 结构/缩进错（`sonarGlobalConfiguration` 必须挂在 `unclassified:` 下） | 回滚备份的 ConfigMap 再重启 |

---

## 6. 已知限制

1. **令牌权限过大**：`sonar-token` 现在既能跑分析又能建 webhook（等于 admin 级），生产上应拆成"分析令牌"和"管理令牌"两把，Jenkins 只拿分析令牌。
2. **webhook 无 secret**：`hasSecret:false`，理论上谁都能往 `/sonarqube-webhook/` POST。生产上应在 Sonar 侧勾选 secret，并让 Jenkins 侧校验。
3. **构建节点无 docker/mvn**：`deploy-prod` 类步骤在这台 Jenkins 上跑不了（没有 docker CLI），演示流水线只做到"编译+扫描+门禁"，镜像构建仍在 GitLab CI 那侧（方案 A 的分工，见 `docs/02-流水线与交付/CI凭据治理.md`）。
4. **项目 key 要分家**：Jenkins 用 `maven-demo-jenkins`，GitLab CI 用 `maven-demo`；同 key 两套流水线交替写会让 "new code" 基线来回跳，门禁结果不稳定。
5. **JCasC 是唯一真相源**：UI 里手工加的 Sonar 配置重启即丢；要长期生效必须落到 `ConfigMap/jenkins-casc`。
