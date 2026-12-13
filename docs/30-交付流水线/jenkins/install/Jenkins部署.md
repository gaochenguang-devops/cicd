---
title: Jenkins 部署说明（192.168.200.12）
service: jenkins
type: install
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-01
---

# Jenkins 部署说明（192.168.200.12）

> 2026-11-25 部署；**2026-11-26 认证已改为 Keycloak OIDC**。单节点 K8s 内以 Deployment + hostPath PVC 运行，数据落宿主机 `/data/jenkins`，登录走 Keycloak（client `jenkins`，scopes 含 `groups`），权限仍用全局矩阵。
>
> 现状要点：① 认证 = OIDC（JCasC 键 `securityRealm.oic`），不再是 LDAP 直连；② 授权 = `globalMatrix`，用显式 `group:`/`user:` 条目（`platform-admins` 管理员，`devops`/`developers` 可构建）；③ `numExecutors=0`，构建跑在 Kubernetes Cloud 创建的 `maven` Pod agent 上；④ Jenkins 是主 CI 流水线入口（拉 GitLab 源码 → Sonar 门禁 → **Kaniko 按 Dockerfile 构建并推 Harbor** → kubectl 部署）。第 7 节"LDAP 抓包"段落为历史排障记录，留作理解 JCasC 登录机制的参考。

## 1. 访问信息

| 项 | 值 |
|---|---|
| 地址 | **http://192.168.200.12:30088** |
| Agent 端口（TCP） | `192.168.200.12:30089` → 容器 50000 |
| 版本 | Jenkins **2.592**（周版，镜像 `jenkins/jenkins:2.592-jdk25`，JDK 25；2026-12-01 由 LTS 2.580.3 升级，同日切 JDK 25） |
| 镜像地址 | `192.168.200.12:30090/library/jenkins:2.592-jdk25`（Harbor `library` 项目，public） |
| 数据目录 | 宿主机 `/data/jenkins`（PV `jenkins-home`，10Gi，hostPath，reclaimPolicy=Retain） |
| 命名空间 | `jenkins` |
| 管理员 | Keycloak/LDAP 组 `platform-admins` 成员（如 `lead01`） |
| 普通用户 | `devops` / `developers` 组成员：只读 + 可触发构建 |
| 账号密码 | LDAP 初始密码 `${LDAP_USER_INIT_PASS}`（与 GitLab/Harbor/Sonar 一致，密码校验在 OpenLDAP） |

**登录方式：点「使用 Keycloak 登录」**（`http://192.168.200.12:30087/realms/corp/...` 回调）。本地 admin 与 `initialAdminPassword` 均未使用——`oicSecurityRealm` 生效后本地账号不能登录。

## 2. 架构

```
浏览器 ──► NodePort 30088 ──► Service jenkins ──► Pod (jenkins ns)
                                                   ├── 容器 jenkins
                                                   │    ├── /var/jenkins_home ← PVC ← hostPath /data/jenkins
                                                   │    └── /var/jenkins_home/casc/jenkins.yaml ← ConfigMap jenkins-casc
                                                   └── initContainer install-plugins（jenkins-plugin-cli 装插件）

认证：Jenkins `securityRealm.oic` ──OIDC──► Keycloak realm corp ──federation──► OpenLDAP
授权：GlobalMatrixAuthorizationStrategy（platform-admins=管理员；devops/developers=可构建）
```

为什么这样选：

- **跑在 K8s** 而不是再起一个 podman 容器：和现有 ArgoCD/Harbor 同一套调度与端口管理，`kubectl` 就能看状态。
- **hostPath + Retain**：单节点没有 StorageClass，`jenkins_home` 用宿主机目录最直观；Pod 重建/升级不会丢数据。
- **CASC（Configuration as Code）**：OIDC 与权限全部写在 `jenkins.yaml`（ConfigMap `jenkins-casc`），进 Git 可审计，改配置不用点 UI。
- **插件由 initContainer 预装**：镜像首启时不必联网装插件，Pod 起来即可用。

## 3. 清单

本机 `manifests\jenkins\`：

| 文件 | 内容 |
|---|---|
| `00-base.yaml` | Namespace、PV/PVC、ConfigMap（`jenkins.yaml`：`oic` 安全域 + globalMatrix(`entries`) + 系统消息 + URL） |
| `10-deployment.yaml` | Deployment（Recreate 策略 + initContainer 装插件 + 探针 + 资源限制）、NodePort Service |
| `31-agent-rbac.yaml` | Kubernetes Cloud 创建 agent Pod 所需 Role/RoleBinding（jenkins 命名空间） |

关键参数：

- `strategy: Recreate`：PVC 是 RWO 宿主机目录，不能两份 Jenkins 同时写。
- `runAsUser/fsGroup: 1000`，宿主机目录需 `chown 1000:1000`。
- 插件清单：`configuration-as-code ldap oic-auth git workflow-aggregator credentials-binding matrix-auth kubernetes prometheus`（连带依赖共 99 个；Blue Ocean 全家桶已移除）。
- 资源：requests 250m/512Mi，limits 2C/2Gi；`JAVA_OPTS=-Xmx1024m`；`numExecutors=2`。
- 探针：startup/readiness 都打 `/login`，避开匿名 403 的 `/`。

## 4. 部署步骤（可重放）

```powershell
cd C:\Users\morning\Desktop\cicd
python scripts\tools\ssh_exec.py --script scripts\sonar-jfrog\1101-inventory-host.sh   # 现状盘点（端口/资源/镜像源）
python scripts\tools\ssh_exec.py --script scripts\jenkins\304-pull-image.sh      # 官方镜像转存 Harbor
python scripts\tools\ssh_exec.py --put "manifests\jenkins\00-base.yaml=>/root/jenkins-manifests/00-base.yaml"
python scripts\tools\ssh_exec.py --put "manifests\jenkins\10-deployment.yaml=>/root/jenkins-manifests/10-deployment.yaml"
python scripts\tools\ssh_exec.py --script scripts\jenkins\307-deploy.sh
python scripts\tools\ssh_exec.py --script scripts\jenkins\322-verify-perms.sh
```

手动等价命令：

```bash
mkdir -p /data/jenkins && chown -R 1000:1000 /data/jenkins
kubectl create ns jenkins
kubectl -n podinfo get secret harbor-regcred -o yaml | sed 's/namespace: podinfo/namespace: jenkins/' | kubectl -n jenkins apply -f -
kubectl apply -f /root/jenkins-manifests/00-base.yaml
kubectl apply -f /root/jenkins-manifests/10-deployment.yaml
```

> OIDC 改了 JCasC 之后不再需要 `jenkins-ldap` secret（旧 secret 若还在可删）。改 ConfigMap 后必须 `rollout restart` 或 `POST /configuration-as-code/reload`。

## 5. 权限矩阵（实测）

| 身份 | 结果 |
|---|---|
| 匿名 | `/` 403，`/login` 200 |
| `dev01`（developers） | 登录成功，authorities 含 `ROLE_DEVELOPERS` / groups；`/manage/` 403、`/script` 403 |
| `ops01`（devops） | 登录成功，authorities 含 `ROLE_DEVOPS` / groups；`/manage/` 403 |
| `lead01`（platform-admins） | 登录成功，`/manage/` 200、`/script` 200（管理员） |

对应 `jenkins.yaml`：

```yaml
securityRealm:
  oic:
    clientId: jenkins
    clientSecret: ${JENKINS_OIDC_SECRET}
    serverConfiguration:
      wellKnown:
        wellKnownOpenIDConfigurationUrl: http://192.168.200.12:30087/realms/corp/.well-known/openid-configuration
        scopesOverride: "openid profile email groups"
    userNameField: preferred_username
    fullNameFieldName: name
    groupsFieldName: groups
    disableSslVerification: true
    userIdStrategy: caseInsensitive
    groupIdStrategy: caseInsensitive
authorizationStrategy:
  globalMatrix:
    entries:
      - group:
          name: platform-admins
          permissions: ["Overall/Administer"]
      - group:
          name: authenticated
          permissions: ["Overall/Read", "Job/Read", "View/Read"]
      - group:
          name: devops
          permissions: ["Job/Build"]
      - group:
          name: developers
          permissions: ["Job/Build"]
```

`groups` 必须由 Keycloak client 的 group membership mapper 输出，否则矩阵里只认 `authenticated`。

## 6. 日常运维

**看状态**

```bash
kubectl -n jenkins get pod,svc,pvc
kubectl -n jenkins logs deploy/jenkins --tail=50
curl -s -o /dev/null -w '%{http_code}\n' http://192.168.200.12:30088/login
```

**改配置（OIDC client、权限、系统消息）**

1. 改本机 `manifests\jenkins\00-base.yaml` 里的 `jenkins.yaml`（同时也改 K8s ConfigMap `jenkins-casc`）；
2. `--put` 到 `/root/jenkins-manifests/` 并 `kubectl apply`；
3. 等 30~60 秒让 ConfigMap 挂载同步，用管理员会话触发 `POST /configuration-as-code/reload`（脚本 `316-set-matrix.sh` 有完整带 Crumb 的写法）；
4. 若只是重启即生效，也可 `kubectl -n jenkins rollout restart deploy/jenkins`。

> 改 OIDC 前先在 Keycloak 侧确认 client `jenkins` 的 redirect URI 是 `http://192.168.200.12:30088/securityRealm/finishLogin`，secret 与 ConfigMap 里一致，否则重启后直接锁在门外。

**装插件**

改 `10-deployment.yaml` 里 initContainer 的 `--plugins` 列表（空格分隔），`kubectl apply` 后 rollout restart；插件已落 `/data/jenkins/plugins`，重启不会重装。

**备份**

```bash
tar czf /root/jenkins-home-$(date +%F).tar.gz -C /data jenkins --exclude=jenkins/war --exclude=jenkins/workspace
```

`/data/jenkins` 里 `jobs/`、`users/`、`credentials.xml`、`plugins/` 是核心；`war/` 是每次启动解包可丢。

**升级**

`podman pull docker.io/jenkins/jenkins:<目标tag>` → tag/push 到 Harbor → 改 `manifests/jenkins/10-deployment.yaml` 的镜像（initContainer 与主容器两处）→ `kubectl apply`。升级前必须备份 `/data/jenkins`。

2026-12-01 已按这个流程把 **2.580.3（lts-jdk21）→ 2.592（先 2.592-jdk21，同日再切 2.592-jdk25）**，完整步骤与实测：

```bash
# 0. 备份（981MB → 768MB 压缩包）
tar -C /data -czf /data/backups/jenkins-home-$(date +%Y%m%d-%H%M%S).tar.gz jenkins

# 1. 拉镜像并推进 Harbor（脚本里用 values 里的 admin 密码登录）
podman pull docker.io/jenkins/jenkins:2.592-jdk25      # label: version=2.592
podman tag  docker.io/jenkins/jenkins:2.592-jdk25 \
            192.168.200.12:30090/library/jenkins:2.592-jdk25
podman push 192.168.200.12:30090/library/jenkins:2.592-jdk25

# 2. 改清单后应用（两处 image 都要改：initContainer install-plugins + 主容器）
#    manifests/jenkins/10-deployment.yaml: harbor.corp.local/library/jenkins:2.592-jdk25
kubectl apply -f manifests/jenkins/10-deployment.yaml
kubectl -n jenkins rollout status deploy/jenkins --timeout=420s

# 3. 验收
kubectl -n jenkins exec deploy/jenkins -- java -version          # openjdk 25.0.x
kubectl -n jenkins exec deploy/jenkins -- curl -sL localhost:8080/prometheus | grep '^default_jenkins_version_info'
# default_jenkins_version_info{version="2.592",} 1.0
```

升级后 4 次构建实测：

| 构建 | 版本/镜像 | 结果 |
| --- | --- | --- |
| #29 | `1.0.29-0da76f987da7` | SUCCESS，部署 dev，`/healthz` = ok |
| #30 | `1.0.30-0da76f987da7` | SUCCESS（补齐 Blue Ocean 依赖并重启后再跑） |
| #31 | `1.0.31-0da76f987da7` | SUCCESS（JDK 25 + 新 JCasC 语法 + 清完 Blue Ocean 后复验） |

**升级时踩到的坑：6 个 Blue Ocean 插件加载失败**

日志 `Failed Loading plugin ... Plugin is missing: blueocean-pipeline-api-impl (1.27.26)`，根因是 `plugins/blueocean-pipeline-api-impl.jpi.tmp` 是 **0 字节的下载残留**。修法：

```bash
curl -sSL -o /tmp/bo-api.hpi \
  https://updates.jenkins.io/download/plugins/blueocean-pipeline-api-impl/1.27.26/blueocean-pipeline-api-impl.hpi
POD=$(kubectl -n jenkins get pod -o jsonpath='{.items[0].metadata.name}')
kubectl -n jenkins cp /tmp/bo-api.hpi $POD:/var/jenkins_home/plugins/blueocean-pipeline-api-impl.jpi
kubectl -n jenkins exec $POD -- sh -c 'rm -f /var/jenkins_home/plugins/blueocean-pipeline-api-impl.jpi.tmp; chown 1000:1000 /var/jenkins_home/plugins/*.jpi'
kubectl -n jenkins rollout restart deploy/jenkins
```

重启后日志不再出现 `Some health checks are reporting as unhealthy: [plugins]`。回滚只需把 `10-deployment.yaml` 的镜像改回 `library/jenkins:lts-jdk21` 并 apply（数据目录不用动，2.592 写入的少量 `config.xml` 兼容 2.580.3）。

> 选型提醒：2.580.3 是当时的 LTS 最新版；2.592 是周版（weekly）。LTS 稳定但更新慢，周版新但每两周一个版本。本次按你的要求走周版，后续若要回 LTS 需等下一个 LTS 基线（约每 3 个月一个）。

## 6.5 告警治理（2026-12-01）

升级后 Jenkins「管理 Jenkins」页与启动日志给出一屏提示，逐条处置如下。

| # | 告警 | 根因 | 处置 | 结果 |
| --- | --- | --- | --- | --- |
| 1 | 19 个插件已弃用（`blueocean*` 16 个 + `jenkins-design-language` 等） | Blue Ocean 停止开发，2.59x 起标记 deprecated | 插件文件整体移入备份目录，重启后不加载 | 插件列表 99 个，`blueocean*`=0；仅失去 Blue Ocean UI，经典 UI 与流水线不受影响 |
| 2 | `'oicSecurityRealm' is obsolete, please use 'oic'` | oic-auth 新版 schema 改名 | JCasC 改 `securityRealm: oic:`，其余字段（`serverConfiguration.wellKnown`、`userNameField`、`properties.escapeHatch`）保持原结构 | 启动日志 0 条 obsolete |
| 3 | `'git' is obsolete, please use 'gitSource'` | git 插件在 JCasC 里换了符号 | 共享库 `modernSCM.scm` 改 `gitSource:` | 共享库 `platform-lib` 正常 |
| 4 | Some permission assignments are ambiguous | `globalMatrix.permissions: "Overall/Administer:platform-admins"` 旧格式，名字无法区分用户/组 | 改 `entries:` + 显式 `group:` 条目 | `config.xml` 全部为 `GROUP:...`；`AmbiguityMonitor.isActivated()=false` |
| 5 | OIDC 未设用户名/组名大小写（SECURITY-3461） | Realm 配置早于该选项 | 显式写 `userIdStrategy: caseInsensitive`、`groupIdStrategy: caseInsensitive`，保持历史行为 | 提示消失；混大小写账号不掉偏好/组 |
| 6 | Java 21 end of life（2027-09-30） | 镜像基于 JDK 21 | 换 `jenkins/jenkins:2.592-jdk25` | `java -version` = Temurin 25.0.5；构建 #31 SUCCESS |
| 7 | Jenkins now enforces CSP by default | 2.59x 默认强制 CSP | 保持默认（安全收益大），提示可 Dismiss | `/login` 200，经典 UI 正常 |
| 8 | New version 2.593 available | Update Center 通告 | 暂不升：Docker Hub 尚无 `2.593-jdk*` 镜像（只有 war） | 留待官方镜像发布后再按升级流程走 |

**第 1 项的落地路径**（实测命令）：

```bash
# 插件目录（容器内 /var/jenkins_home/plugins，宿主 /data/jenkins/plugins）
TS=$(date +%Y%m%d-%H%M%S); BK=/data/backups/plugins-removed-$TS; mkdir -p $BK
cd /data/jenkins/plugins
for f in $(ls -1 | grep -E '^(blueocean|jenkins-design-language)'); do mv "$f" $BK/; done
chown -R 1000:1000 $BK
kubectl -n jenkins rollout restart deploy/jenkins
kubectl -n jenkins exec deploy/jenkins -- sh -c 'ls plugins | grep -cE "^(blueocean|jenkins-design-language)"'   # 0
```

**第 2/3/4/5 项的落地路径**：改的是 `manifests/jenkins/jenkins-casc-full.yaml`（集群里对应 ConfigMap `jenkins-casc`，挂载到容器 `/var/jenkins_home/casc/jenkins.yaml`），改完 `kubectl create cm ... --dry-run=client -o yaml | kubectl apply -f -`，等卷同步（约 5–10s，`..data` 软链更新）再重启或 `POST /configuration-as-code/reload`。当前关键片段：

```yaml
jenkins:
  securityRealm:
    oic:                     # 不是 oicSecurityRealm
      ...
      userIdStrategy: "caseInsensitive"
      groupIdStrategy: "caseInsensitive"
  authorizationStrategy:
    globalMatrix:
      entries:               # 不是 permissions:
        - group:
            name: "platform-admins"
            permissions: ["Overall/Administer"]
        - group:
            name: "authenticated"
            permissions: ["Overall/Read", "Job/Read", "View/Read"]
```

**未处理的两项（需要额外决策/资源）**：

- **内置节点构建安全提示**：当前 `numExecutors=2`、0 个 agent，所有构建都在 controller 上。消警需要接 agent 或 K8s Cloud（`/computer/new`、`/manage/cloud`），且 agent 镜像要自带 Maven/JDK/kubectl。把 `numExecutors` 直接调 0 会让流水线停摆，不能当解法。
- **2.593**：war 已发布但官方 Docker 镜像 tag（`2.593-jdk21`/`2.593-jdk25`）在 Docker Hub 仍 404，等镜像发布后再升，避免自建 war 镜像偏离官方基线。

**回滚**：镜像改回 `library/jenkins:2.592-jdk21`（或 `lts-jdk21`）再 apply；JCasC 回滚用 `/tmp/casc-backup.yaml`（本次改前的 ConfigMap 内容）或 Git 历史；插件从 `/data/backups/plugins-removed-*` 移回 `plugins/` 后重启。

**顺带扫描**：2.592-jdk25 推 Harbor 后手动触发 Trivy（v0.75.0），结果 508 条（Critical 1 / High 83 / Medium 181 / Low 221 / Unknown 22，可修 47），主要是 Debian 13 基础包。它不影响「Jenkins 自身可用性」，但与业务镜像 0 漏洞的基线差距大；若要收紧，下一步应基于该镜像做 `apt-get upgrade` 的硬化变体并重新扫描，而不是长期直接用官方全量镜像。


## 6.6 Kubernetes Cloud 分布式构建（2026-12-01）

控制器不再执行构建，所有 Job 跑在动态创建的 Pod agent 上。这样同时消掉了「Building on the built-in node can be a security issue」告警。

**组成**

| 部件 | 内容 |
| --- | --- |
| Cloud | JCasC `jenkins.clouds[0].kubernetes`，name `k8s`，namespace `jenkins` |
| Pod 模板 | 名称/标签均为 `maven`，`serviceAccount: jenkins-deployer`，`imagePullSecrets: harbor-regcred` |
| Agent 镜像 | `harbor.corp.local/library/jenkins-agent:jdk21-maven-kubectl`（inbound-agent:jdk21 + Maven 3.9.9 + kubectl v1.32.13 + git/curl，JDK 21） |
| 控制器执行器 | `numExecutors: 0`（纯调度，不跑构建） |
| 回连地址 | `jenkinsUrl: http://jenkins-metrics.jenkins.svc.cluster.local:8080`，`jenkinsTunnel: jenkins.jenkins.svc.cluster.local:50000` |
| RBAC | `manifests/jenkins/31-agent-rbac.yaml`：jenkins 命名空间 Role `jenkins-agent-manager`（pods 增删查 + logs/exec），绑到 `jenkins-deployer` |
| 流水线 | `agent { label 'maven' }`；`MAVEN_HOME=/opt/maven`，共享库 Maven 命令改为 PATH 中的 `mvn` |

**JCasC 片段**

```yaml
jenkins:
  numExecutors: 0
  clouds:
    - kubernetes:
        name: "k8s"
        serverUrl: "https://kubernetes.default.svc"
        namespace: "jenkins"
        jenkinsUrl: "http://jenkins-metrics.jenkins.svc.cluster.local:8080"
        jenkinsTunnel: "jenkins.jenkins.svc.cluster.local:50000"
        skipTlsVerify: true
        containerCapStr: "6"
        podRetention: "never"
        templates:
          - name: "maven"
            label: "maven"
            serviceAccount: "jenkins-deployer"
            idleMinutes: 5
            imagePullSecrets:
              - name: "harbor-regcred"
            containers:
              - name: "jnlp"
                image: "harbor.corp.local/library/jenkins-agent:jdk21-maven-kubectl"
                alwaysPullImage: true
                workingDir: "/home/jenkins/agent"
                ttyEnabled: true
```

**Agent 镜像构建**（在 192.168.200.12 上执行，Maven 与 kubectl 直接复用宿主文件，不走外网下载）：

```bash
mkdir -p /tmp/agent-build && cd /tmp/agent-build
cp -a /data/jenkins/tools/apache-maven-3.9.9 .
cp /usr/bin/kubectl .
cat > Containerfile <<'EOF'
FROM docker.io/jenkins/inbound-agent:latest-jdk21
USER root
RUN apt-get update && apt-get install -y --no-install-recommends git curl ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY apache-maven-3.9.9 /opt/maven
COPY kubectl /usr/local/bin/kubectl
RUN chmod +x /usr/local/bin/kubectl && chown -R jenkins:jenkins /opt/maven
ENV MAVEN_HOME=/opt/maven PATH=/opt/maven/bin:$PATH
USER jenkins
EOF
podman build -t jenkins-agent:jdk21-maven-kubectl .
podman tag  jenkins-agent:jdk21-maven-kubectl \
  192.168.200.12:30090/library/jenkins-agent:jdk21-maven-kubectl
podman push --tls-verify=false \
  192.168.200.12:30090/library/jenkins-agent:jdk21-maven-kubectl
```

**验收（构建 #33，实测 183 秒）**：

```text
Agent maven-nqqpp is provisioned from template maven
image: harbor.corp.local/library/jenkins-agent:jdk21-maven-kubectl
提交 df218125266d，版本 1.0.33-df218125266d
[deployService] /healthz HTTP=200
```

`/computer` 里内置节点 `exec=0`，激活告警列表中 `ControllerExecutorsNoAgents` 已消失。Job 结束后 Pod 保留 5 分钟（`idleMinutes: 5`）再由 Reaper 回收。

**两个坑（已实测）**

1. **`jenkins:80→8080` 那一跳仍会 Empty reply**，agent 用 `http://jenkins.jenkins.svc.cluster.local:8080` 连不上。改用已有 `jenkins-metrics` Service（8080→8080）后，Pod 日志出现 `Agent discovery successful` / `Connected`。50000 隧道走 `jenkins` Service 正常。
2. **改 Cloud 后旧 agent 会报 `Unable to resolve pod template from id=...`**：模板 ID 变了但旧 KubernetesSlave 还在。删掉遗留 `maven-*` Pod 后重新触发构建即可，不要以为 RBAC 或网络有问题。
3. agent 里没有控制器的 `/var/jenkins_home/tools` 路径，共享库原先硬编码的 mvn 绝对路径会直接 `command not found`；已统一改为 `mvn`（PATH 由 `MAVEN_HOME` 注入）。
4. 每个 Pod 的 `~/.m2` 是空的，首次构建要下全部依赖（#33 约 3 分钟）。要提速可后续给 `/home/jenkins/.m2` 挂 PVC 或预热镜像；当前先保证隔离性。

## 6.7 镜像构建改为 Dockerfile + Kaniko（2026-12-01）

Jib 不再参与构建：`pom.xml` 里的 `jib-maven-plugin` 已删，`buildAndPushImage` 改为在 Pod 内的 `kaniko` 容器里按仓库里的 `Dockerfile` 构建并推 Harbor。本地 `docker build` 与流水线走同一份 Dockerfile。

**仓库侧**

```text
demo-maven/
├── Dockerfile          # 运行时镜像：eclipse-temurin:21-jre-alpine-patched + target/maven-demo.jar
├── .dockerignore       # 排除 .git、deploy、*.md，只放行 target/maven-demo.jar
├── pom.xml             # 删掉 jib 插件；maven-jar-plugin 写 Main-Class=com.corp.demo.App
└── Jenkinsfile         # ⑤ 阶段包在 container('kaniko') 里
```

Dockerfile 只做运行时装配，编译、单测、Sonar 门禁仍由前面的 Maven 阶段完成，避免重复编译：

```dockerfile
FROM 192.168.200.12:30090/library/eclipse-temurin:21-jre-alpine-patched
ARG APP_VERSION=dev
ENV APP_VERSION=${APP_VERSION} JAVA_OPTS="-Xms128m -Xmx512m"
RUN addgroup -S app && adduser -S -G app app
WORKDIR /app
COPY --chown=app:app target/maven-demo.jar /app/app.jar
USER app
EXPOSE 8080
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar /app/app.jar"]
```

**Kaniko 容器**

官方 `gcr.io/kaniko-project/executor` 是 scratch 镜像，没有 `sh`/`cat`，无法作为 Jenkins 的常驻容器。仓库提供 `manifests/jenkins/kaniko/Containerfile`：把 executor 拷进 alpine 并加 `bash/curl`，推到 `library/kaniko-executor:v1.23.2-shell`。Pod 模板增加第二个容器：

```yaml
- name: "kaniko"
  image: "192.168.200.12:30090/library/kaniko-executor:v1.23.2-shell"
  alwaysPullImage: true
  command: "cat"
  ttyEnabled: true
```

共享库的构建命令（节选，完整见 `vars/buildAndPushImage.groovy`）：

```bash
export DOCKER_CONFIG=/kaniko/.docker          # Kaniko 只认 docker config.json
mkdir -p /kaniko/.docker
AUTH=$(printf '%s:%s' "$HARBOR_USER" "$HARBOR_PASS" | base64 -w0)
printf '{"auths":{"192.168.200.12:30090":{"auth":"%s"}}}' "$AUTH" > /kaniko/.docker/config.json

/kaniko/executor \
  --context=dir://$WORKSPACE \
  --dockerfile=$WORKSPACE/Dockerfile \
  --build-arg=APP_VERSION=$APP_VERSION \
  --destination=192.168.200.12:30090/apps/maven-demo:$APP_VERSION \
  --insecure-registry=192.168.200.12:30090 --insecure-pull --skip-tls-verify \
  --snapshot-mode=redo
```

**验收（构建 #36 冷 Pod 298 秒；#39 复用 idle agent 55 秒，均 SUCCESS）**

```text
提交 03971b9a3e2d，版本 1.0.39-03971b9a3e2d
INFO[0005] COPY --chown=app:app target/maven-demo.jar /app/app.jar
INFO[0005] Pushed 192.168.200.12:30090/apps/maven-demo@sha256:2742ba3a7b84e5f5bd33c3d4c6e2374911a318ed28afe5344d08659c891640ac
manifest_http=200（首读 412，等待扫描后复读 200）
[deployService] /healthz HTTP=200
[deployService] / 响应: {"app":"maven-demo","version":"1.0.39-03971b9a3e2d","env":"dev","total":71.09}
```

**踩过的坑**

| 现象 | 根因 | 处理 |
| --- | --- | --- |
| 构建 #34 `unknown flag: --compressed` | 该参数在 Kaniko v1.23.2 不存在（只有 `--compressed-caching`） | 去掉 |
| `error checking push permissions ... UNAUTHORIZED` | 未设 `DOCKER_CONFIG`，Kaniko 去 `$HOME/.docker` 找凭据 | `export DOCKER_CONFIG=/kaniko/.docker` |
| #35 部署后 Pod `CrashLoopBackOff`，日志 `no main manifest attribute` | Jib 时代 Main-Class 由 Jib 写，裸 jar 没有 | `maven-jar-plugin` 显式写 `Main-Class` |
| #35 中途 `Pod Evicted ... low on ephemeral-storage` | 节点根盘只剩 ~9.7G，低于 kubelet 驱逐阈值，Kaniko 解包基础镜像触发驱逐 | 清理闲置 podman 镜像（释放约 4G），构建前留 ≥12G |
| `manifest_http=412` | Harbor `prevent_vul=high` 在扫描未完成时拒绝 manifest 读取，不是推送失败 | 扫描完成后复测为 200；构建日志里的 `Pushed ...@sha256:` 才是推送成功的判据 |
| 官方 Kaniko 镜像容器起不来 | 官方镜像是 scratch，没有 `cat`/`sh` | 用 `kaniko/Containerfile` 自建带 shell 的镜像 |




1. **镜像名不是 `library/jenkins`**：Docker Hub 上 Jenkins 官方镜像是 `jenkins/jenkins`，`library/jenkins` 报 `manifest unknown`；DaoCloud 镜像站还把 jenkins 列入"不在白名单"。最终直接从 `docker.io/jenkins/jenkins:lts-jdk21` 拉取（走 podman 配置的 mirror 失败后自动回退官方源）成功。
2. **JCasC 全局授权符号是 `globalMatrix`**：写 `authorizationStrategy: matrix` 会抛 `UnknownAttributesException: No AuthorizationStrategy implementation found for matrix`，而且是在 boot 阶段 → CrashLoopBackOff。矩阵插件的 CASC 配置器类只有 `GlobalMatrixAuthorizationStrategyConfigurator` / `ProjectMatrixAuthorizationStrategyConfigurator`。
3. **登录调试必须带 `Jenkins-Crumb`**（LDAP 时代记录，OIDC 下同样适用）：Jenkins 2.59x 的登录表单含隐藏 crumb。直接用 `j_username/j_password` POST 会 302 到 `/loginError`，且不会发起任何认证请求。正确姿势：先 GET `/login` 拿 crumb（`name="Jenkins-Crumb" ... value="..."`），再带 `Jenkins-Crumb` 提交。切到 OIDC 后 `j_username` 表单已不存在，脚本化验证请走 `curl -c jar -L 'http://192.168.200.12:30088/securityRealm/commenceLogin?from=%2F'` 跟着 302 到 Keycloak，或直接用 REST API + API Token。
4. **同一 cookie 会话不能换用户登录**：同一 JSESSIONID 先登 dev01 再登 lead01 会被判失败；每个用户用独立 cookie jar。
5. **hostPath 权限**：容器以 uid 1000 运行，宿主机 `/data/jenkins` 必须 `chown 1000:1000`，否则 `Permission denied (13)`。
6. **引导顺序**：首次启动若 JCasC 直接写 `globalMatrix` 也可（已验证重启后正常）；当时为了排错先用 `loggedInUsersCanDoAnything` 起服务，再用 reload 切到 globalMatrix。保留这个套路可作为"配置写坏后的救急"：临时把 ConfigMap 里的授权策略换成 `loggedInUsersCanDoAnything`，重启即恢复登录，改好再 reload。

## 6.8 JCasC 目录化与零重启热更新（2026-12-01）

原来的做法是"一个 `jenkins-casc-full.yaml` 全量喂给 JCasC"，问题有两个：改一行配置就得重建 Pod 才生效；而在 Web UI 上改的东西只要重启就会被 JCasC 全量覆盖回去。生产上这两条都不能接受，现改为**目录模式 + reload 热更新**。

### 结构

```
manifests/jenkins/casc/
├── 00-credentials.yaml   # credentials（凭据唯一权威来源）
├── 10-core.yaml          # jenkins: systemMessage / numExecutors / clouds / securityRealm / globalMatrix
└── 20-plugins.yaml       # unclassified: mailer / email-ext / sonar / location / globalLibraries
```

Deployment 侧两处改动：

- 环境变量 `CASC_JENKINS_CONFIG=/var/jenkins_home/casc`（**目录**，不再是单文件路径）；
- ConfigMap `jenkins-casc` 用 `items` 把三个 key 精确映射到该目录，避免多出 `..data` 之外的文件把 JCasC 读崩。

这个切换本身需要一次 rollout，**之后所有配置变更都不再重启**。

### 生效方式

```bash
# 本地改完 casc/*.yaml 后
JENKINS_PASS='<breakglass 口令>' bash manifests/jenkins/apply-casc.sh manifests/jenkins/casc
```

`apply-casc.sh` 做五件事，其中第 4 步是关键：

1. `python3 + yaml` 体检：语法、**顶层键不重复**（多文件拼目录时最容易撞 `credentials`/`jenkins`/`unclassified`）、必备键存在；
2. 备份当前 ConfigMap 到 `/tmp/jenkins-casc-backup-<时间戳>.yaml`；
3. `kubectl create configmap jenkins-casc --from-file=<dir> --dry-run=client -o yaml | kubectl apply -f -`；
4. **轮询 Pod 内挂载文件的 sha256 直到与本地一致**——kubelet 同步 ConfigMap 到卷实测有 3~72s 延迟，不等就直接 reload 会读到旧内容（首次踩坑现象：`debugMode` 改了、reload 也 302 了，但 `config.xml` 里还是 `true`）；
5. 登录拿 crumb → `POST /configuration-as-code/reload`（302 即成功）→ 冒烟 `/login` 200 并打印 Pod `RESTARTS`。

### 实测证据

| 变更 | 结果 |
|---|---|
| `email-ext.debugMode: true → false` | reload 302，`config.xml` 中 `debugMode` 立即变为 `false`，`RESTARTS=0` |
| `systemMessage` 追加 `[hot-reload-verified]` | `/var/jenkins_home/config.xml` 立即变化，Pod 仍是 `jenkins-5d9cc7db7d-n4x88`，`RESTARTS=0` |

### 边界（必须写清楚，否则还会踩）

- JCasC 声明的是**全量**：`credentials` 是顶层全量声明，每次加载按它重建凭据仓库，脚本/UI 临时加的凭据 reload 后就没了（历史故障：`Could not find credentials entry with ID 'prod-approver-emails'`）。所以凭据只能进 `00-credentials.yaml`。
- 因此"Web UI 改完重启会恢复"是**设计如此**，不是 bug：**Git 里的 casc 目录才是唯一权威**，UI 只当临时调试用；调试定稿后必须回写 Git 再 apply。
- JCasC 里 `globalNodeProperties` 在当前版本没有对应 configurator，放到 `unclassified:` 报 `UnknownAttributesException`、放顶层报 `UnknownConfiguratorException`，**两种都把 Jenkins 打成 BootFailure**。所以全局环境变量不要走 JCasC，改用 Deployment `envFrom` 注入 Secret。
- 回滚：`kubectl apply -f /tmp/jenkins-casc-backup-<时间戳>.yaml` 后 `POST /configuration-as-code/reload`，无需重启。

## 6.9 GitLab Push 自动触发与分支/tag 发布策略（2026-12-01）

### 插件与 hook

- init 容器插件列表里必须写 **`gitlab-plugin`**：写 `gitlab` 会去 update center 找不存在的插件，直接 `Init:CrashLoopBackOff`。落地版本 `gitlab-plugin@1.2169.v80265e3a_2f4d`。
- webhook 端点格式是 `/project/<jobName>`，本环境为 `http://192.168.200.12:30088/project/maven-demo-pipeline`，token 与 `.env` 的 `GITLAB_WEBHOOK_TOKEN` 一致（`secretToken` 对不上直接 403）。
- **`tag_push_events` 默认是 false**：只开 `push_events` 时 tag 推送根本不会投递（GitLab 侧连投递记录都没有）。实测必须显式 `PUT /projects/:id/hooks/:hook_id` 打开 `tag_push_events`。
- **触发器不进代码仓**：`triggers { gitlab(...) }` 写进 Jenkinsfile 意味着把共享密钥提交上去（pre-commit 的 `scan.py` 会直接拦）。改为触发器属于**任务配置**：由 `scripts/jenkins/368-create-job.sh` 从 `.env` / 环境变量读 `GITLAB_WEBHOOK_TOKEN` 生成 `config.xml` 的 `<GitLabPushTrigger>`，落库时 Jenkins 自行加密。Jenkinsfile 只管"事件来了怎么判定"，不持有密钥。实测（#56）：把 `triggers` 块从 Jenkinsfile 删掉后，push `dev` 仍然自动触发，`config.xml` 里触发器与 `secretToken` 保持不变。
- 若曾用 `env.XXX` 写 `secretToken`，job `config.xml` 会是空 `<secretToken>`、webhook 返 403；改完触发器后属性在**下一次构建**才刷新。

### 分支 / tag 策略

| 事件 | 判定 | 环境 | 部署 | 卡点 |
|---|---|---|---|---|
| push `dev` | `gitlabBranch=dev` | dev | 直接部署 `dev-app` | 无 |
| push `test` | `gitlabBranch=test` | test | 直接部署 `test-app` | 无 |
| push `main` | `gitlabBranch=main` | prod | 部署 `prod-app` | ⑦ 生产审批（邮件 + input） |
| push tag | `gitlabBranch=refs/tags/vX`、`gitlabActionType=TAG_PUSH` | prod | 部署 `prod-app` | ⑦ 生产审批 |
| 其他分支 | 默认 | dev | **不部署** | — |

tag 推送时插件注入的是完整 ref（`refs/tags/v1.0.50`），`gitCheckout` 需按 `ref` 参数精确拉取，否则 `checkout scm` 拿不到 tag 指向的 commit。另外 `gitlabActionType` 对 tag 是 `TAG_PUSH` 而不是 `PUSH`，判定自动触发时两者都要算，否则日志会误报"手动/API"。

### 审批的自动化提交（此前卡住的点）

`POST /job/<job>/<n>/input/<id>/submit` 只带 `proceed=批准发布` 会 400 —— `This page expects a form submission but had only {proceed=[...]}`，因为 Stapler 认为没有表单结构化数据；而 `abort=Abort` 反而能 302。补上 `json` 字段即可：

```bash
curl -s -o /dev/null -w '%{http_code}\n' -b jar -H "$CRUMB_FIELD: $CRUMB" \
  -d 'json={"parameter":[]}' --data-urlencode 'proceed=批准发布' \
  "http://192.168.200.12:30088/job/maven-demo-pipeline/55/input/<id>/submit"
# → 302，构建继续
```

Clarification：这个接口只解决"能不能用脚本点"，生产上仍然要求**人**在登录态下点审批（`submitter: platform-admins`），脚本仅用于回归验证。

### 端到端实测记录

| 构建 | 触发 | 日志判定 | 结果 |
|---|---|---|---|
| #50 | push dev | `分支=dev tag=false 环境=dev 部署=true` | SUCCESS，部署 `dev-app`，`/healthz` 200 |
| #51 | push test | `分支=test … 环境=test` | SUCCESS，部署 `test-app` |
| #52 | push tag `v1.0.50` | `gitlabActionType=TAG_PUSH`、`gitlabBranch=refs/tags/v1.0.50`、`tag=true 环境=prod` | 邮件发出后停在 `input`，驳回 → FAILURE + 终止邮件 |
| #55 | push main | `分支=main tag=false 环境=prod 部署=true` | 邮件发出 → 批准 → 部署 `prod-app` 2 副本，`/healthz` 200，`/` 返回 `"env":"prod"` |

## 8. 与 Sonar / Artifactory 接线（未做，方案如下）

Jenkins 现在是独立可用的，但没有接进质量与制品链路。要接的话按下面三步：

```groovy
// 1) 质量门禁：在构建前插一个 stage
stage('Sonar') {
  steps {
    withCredentials([string(credentialsId: 'sonar-token', variable: 'SONAR_TOKEN')]) {
      sh '''podman run --rm --network host -e SONAR_HOST_URL=http://192.168.200.12:30091 \
        -e SONAR_TOKEN=$SONAR_TOKEN -v "$WORKSPACE:/usr/src" -w /usr/src \
        192.168.200.12:30090/library/sonar-scanner-cli:latest sonar-scanner \
        -Dsonar.projectKey=<项目key> -Dsonar.qualitygate.wait=true'''
    }
  }
}
```

```groovy
// 2) 制品上传：Jenkins 自带 Artifactory 插件（需装 artifactory 插件）或直接 curl
sh '''curl -u "$ARTI_USER:$ARTI_PASS" -T dist/app.tar.gz \
  "http://192.168.200.12:30092/artifactory/build-artifacts/<项目>/jenkins/${BUILD_NUMBER}/app.tar.gz"'''
```

3. 凭据统一放 Jenkins Credentials（`sonar-token`、`arti-user`、`arti-pass`），不要写进 Jenkinsfile；仓库侧建议用 GitLab Project Access Token（只读该仓库）而不是 root PAT。

其余可选：

- **K8s 动态 agent**：已装 `kubernetes` 插件，配 cloud 后可用 `podTemplate` 跑构建，避免污染 master（当前 master 有 2 个 executor）。
- **和现有流水线的关系**：GitLab CI 已覆盖 podinfo 的"扫描→构建→制品→部署"，Jenkins 更适合"需要人工审批/长流程/多仓库编排"的任务，两者并存不必互相替代。
- **HA/多副本**：当前 `replicas: 1` + Recreate，是单点；要做高可用需换 NFS/CephFS 共享存储并拆 controller/agent，单节点环境下不划算。

## 9. 相关脚本

见 `scripts\README.md` 的 `jenkins\` 小节（301~323）：探测、拉镜像、部署、登录/权限验证、以及排障用的抓包与 JCasC 错误解析脚本，全部可重放。




