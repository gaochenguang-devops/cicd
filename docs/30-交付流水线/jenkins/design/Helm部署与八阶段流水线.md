---
title: Helm 部署与八阶段流水线
service: jenkins
type: design
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-09
---

# Helm 部署与八阶段流水线

`demo-maven` 从"kubectl 部署 + 9 阶段"改成"Helm 部署 + 8 阶段"，并把手工作业全部脚本化。三个环境都已端到端跑通，生产走了完整审批。

> 全部数据来自 2026-12-09 的真实构建（#62~#66），不是设计稿。

## 一、八个阶段

| # | 阶段 | 关键动作 | 失败行为 |
| --- | --- | --- | --- |
| ① | 参数校验 | 按事件判定目标环境；`prod` 只允许 `main` 或 tag | `error()` 中断 |
| ② | 代码拉取 | `gitCheckout` 取 commit 短 sha，拼出版本号 `1.0.<N>-<sha8>` | 中断 |
| ③ | Maven 打包（依赖走 Nexus） | `mvn -s settings.xml`，`mirrorOf=*` 指向 `maven-public`；构建后 grep 日志，出现 `Downloading from central` 直接失败 | 中断 |
| ④ | Sonar + 质量门禁 | 扫描后查 `qualitygates/project_status`，非 `OK` 中断 | 中断 |
| ⑤ | 发布 jar 到 Artifactory | jar + `.sha256` + `build-info.json`；顺带按 Maven 坐标推一份到 Nexus | 中断 |
| ⑥ | 从 Artifactory 取 jar 构建镜像 | 下载 → 比 sha256 → 校验 MANIFEST 的 `Main-Class` → Kaniko 构建 → 推 Harbor | 中断 |
| ⑦ | 生产审批 | 仅 prod：HTML 邮件 + `input`，240 分钟超时即失败 | 等人工 |
| ⑧ | Helm 部署到 K8s | `helm upgrade --install --wait --atomic` + `rollout status` + `/healthz` 冒烟 | 失败自动回滚 |

`notifyOpenProject` 放在 `post.always`，不占阶段。

## 二、实测结果

| 环境 | 构建 | 耗时 | 镜像 tag | Helm revision | 冒烟 |
| --- | --- | --- | --- | --- | --- |
| dev-app | #64 SUCCESS | 80.9 s | `1.0.64-1125220f4d83` | 2 | 200，`env=dev` |
| test-app | #65 SUCCESS | 50.8 s | `1.0.65-1125220f4d83` | 1（首次接管存量资源） | 200，`env=test` |
| prod-app | #66 SUCCESS | 560.5 s（含等审批） | `1.0.66-1125220f4d83` | 1（首次接管，2 副本滚动） | 200，`env=prod` |

冒烟响应体（`398-verify-helm-deploy.sh` 集群内实测）：

```
dev : {"app":"maven-demo","version":"1.0.64-1125220f4d83","env":"dev","total":71.09}
test: {"app":"maven-demo","version":"1.0.65-1125220f4d83","env":"test","total":71.09}
prod: {"app":"maven-demo","version":"1.0.66-1125220f4d83","env":"prod","total":71.09}
```

jar 体积 5386 B，Artifactory 远端与本地 sha256 一致。#66 的审批日志：`Approved by 晨光 高 高` → `[productionApproval] 已由 gaochenguang 批准，继续部署` → `revision 1` → `/healthz HTTP=200`。

失败的两次：#62/#63 都是 `helm: not found`（agent pod 复用旧镜像），#64 删 pod 后通过。这个坑写进了 §六 第 1 条。

## 三、代码与配置在哪

### 流水线仓库（`root/demo-maven`，本地镜像在 `jenkins-pipeline/demo-maven/`）

| 文件 | 作用 |
| --- | --- |
| `Jenkinsfile` | 8 阶段定义 |
| `settings.xml` | Maven 走 Nexus：`mirrorOf=*` + `server id=nexus` + `profile corp`（含 `pluginRepository`） |
| `Dockerfile.runtime` | 制品构建用，只 `COPY app.jar`；与源码版 `Dockerfile` 的差别只有这一行 |
| `helm/maven-demo/Chart.yaml` | `version 1.0.0`、`appVersion 1.0.0`（仅作 `image.tag` 兜底） |
| `helm/maven-demo/values.yaml` | 公共默认：`fullnameOverride: maven-demo`、探针、资源、`imagePullSecrets: harbor-regcred` |
| `helm/maven-demo/values-{dev,test,prod}.yaml` | 环境差异：`DEPLOY_ENV` + 副本数（dev/test 1、prod 2） |
| `helm/maven-demo/templates/*.yaml` | `deployment.yaml`、`service.yaml`、`_helpers.tpl`、`NOTES.txt` |

`fullnameOverride` 固定为 `maven-demo` 是刻意的：Deployment 的 `spec.selector` 不可变，历史 selector 就是 `app: maven-demo`，改名会在升级时报 `field is immutable`。

### 共享库（`root/jenkins-shared-library`，本地镜像在 `jenkins-pipeline/shared-library/`）

| 文件 | 作用 |
| --- | --- |
| `vars/mavenPackage.groovy` | 新增 `settingsFile` / `goals` 参数；`#!/bin/bash` + `pipefail`；核对依赖来源 |
| `vars/fetchArtifact.groovy` | 从 Artifactory 取 jar，校验 sha256 与 `Main-Class` |
| `vars/helmDeploy.groovy` | 环境→命名空间映射、upgrade、`helm status`、`rollout`、`/healthz` 冒烟 |
| `vars/publishArtifact.groovy` | 未改，⑤ 复用 |
| `vars/publishToNexus.groovy` | 未改，⑤ 里顺带调用 |
| `local-test/` | 本地调试工具，不用 Jenkins 就能跑 `vars`/`src` |

### 基础设施（`manifests/jenkins/`、`scripts/jenkins/`）

| 文件 | 作用 |
| --- | --- |
| `manifests/jenkins/30-deploy-rbac.yaml` | `ci-deployer` 补 `secrets` 读写与 `delete`（Helm 存 release 必需） |
| `manifests/jenkins/casc/10-core.yaml` | agent 镜像 tag 改为 `jdk21-maven-kubectl-helm` |
| `manifests/jenkins/agent/Containerfile` | agent 镜像构建上下文：底包 + `COPY helm` |
| `scripts/jenkins/393-helm-rbac.sh` | 应用 RBAC 并用 `kubectl auth can-i` 逐项自检 |
| `scripts/jenkins/394-helm-adopt.sh` | 给存量 Deployment/Service 打 Helm 归属标记 |
| `scripts/jenkins/395-build-agent-helm.sh` | 构建并推送带 helm 的 agent 镜像 |
| `scripts/jenkins/396-switch-agent-image.sh` | 改 JCasC 镜像 → reload → 删复用 pod（三件一起做） |
| `scripts/jenkins/397-trigger-build.sh` | 按环境触发并轮询，停在审批会提示 |
| `scripts/jenkins/398-verify-helm-deploy.sh` | 验 release、镜像、Pod、`/healthz`、可回滚版本 |

## 四、三个关键实现

### 1. 为什么必须先 adopt

存量 Deployment 是 kubectl 部署的，Helm 不知道它们存在，`helm upgrade --install` 会报
`rendered manifests contain a resource that already exists`。

Helm 3.16 没有 `--take-ownership`（3.17 才有），只能手工补三样：

```bash
kubectl -n <ns> label deploy maven-demo app.kubernetes.io/managed-by=Helm --overwrite
kubectl -n <ns> annotate deploy maven-demo \
  meta.helm.sh/release-name=maven-demo \
  meta.helm.sh/release-namespace=<ns> --overwrite
# Service 同样处理
```

`394-helm-adopt.sh` 把三个命名空间的四步都串起来了。

### 2. 为什么 agent 镜像里要塞 helm

原 agent 只有 jdk21/maven/kubectl。三条路里选了"打进镜像"：

- hostPath 挂宿主机 `/usr/local/bin/helm`：单节点能用，加节点或换节点就断，且路径耦合
- `apk/apt` 装：Debian 13 源里的 helm 版本旧，还要额外配源
- `COPY` 静态二进制：helm 是静态链接 Go 二进制（`ldd` 无依赖，57 MB），最省事

`395-build-agent-helm.sh` 从宿主机复制二进制再 build/push。

### 3. 为什么改完 JCasC 还要删 pod

`396-switch-agent-image.sh` 一次做三件事，缺一个都不生效：

1. 精确替换 ConfigMap（断言只匹配 1 处，防止静默改错）
2. `POST /configuration-as-code/reload`（CM 改了 Jenkins 不知道）
3. **删掉空闲的 agent pod**（`idleMinutes` 会让旧 pod 被复用，继续跑旧镜像）

第 3 步是我踩坑的地方：#62/#63 两次 `helm: not found`，日志里 pod 名一直是 `maven-vh81p`，查创建时间是前一天。

## 五、操作手册

### 发一个环境

```bash
python scripts/tools/ssh_exec.py --script scripts/jenkins/397-trigger-build.sh
# 默认 dev + 部署；发 test/prod 就改脚本顶部的 ENVIRONMENT 默认值
```

或直接打 API：

```bash
curl -u "breakglass:$PASS" -X POST \
  "http://192.168.200.12:30088/job/maven-demo-pipeline/buildWithParameters?ENVIRONMENT=prod&DEPLOY=true"
```

prod 会在 ⑦ 停下发邮件，去构建页点 **Proceed** 才真正部署，点 **Abort** 放弃。

### 看状态

```bash
python scripts/tools/ssh_exec.py --script scripts/jenkins/398-verify-helm-deploy.sh
```

或手工：

```bash
helm -n dev-app list
helm -n dev-app history maven-demo
helm -n dev-app get values maven-demo          # 看这次实际生效的 values
kubectl -n dev-app get pods -l app=maven-demo
```

### 回滚

```bash
helm -n dev-app rollback maven-demo        # 回上一版（不重新构建，秒级）
helm -n dev-app rollback maven-demo 1      # 回到指定 revision
```

`--atomic` 保证升级失败会自动回到上一版，不会留半死不活的状态。回滚是整份 Deployment 状态回退（含 env、副本、探针），比 `kubectl set image` 干净。

## 六、报错对照

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `helm: command not found` | agent pod 复用旧镜像 | `396-switch-agent-image.sh`，或手工 `kubectl -n jenkins delete pod <maven-xxx>` |
| `secrets is forbidden` | `ci-deployer` 缺 secrets 权限 | 跑 `393-helm-rbac.sh` |
| `resource already exists and cannot be imported` | 存量资源没打 Helm 标记 | 跑 `394-helm-adopt.sh` |
| `field is immutable`（selector） | chart 名字或 selector 与历史不一致 | 保持 `fullnameOverride: maven-demo` 和 `app: maven-demo` |
| `Downloading from central` 导致失败 | `settings.xml` 没生效 | 确认命令行里真有 `-s settings.xml`，mirror 的 `<id>` 与 server id 一致 |
| Maven 失败但流水线继续 | `sh` 是 dash，`pipefail` 无效 | 脚本首行 `#!/bin/bash` |
| `sha256 不一致` | 制品上传不完整 | 重跑 ⑤，别手改 sha 文件 |
| 审批卡住 | 无人处理，240 分钟后超时 | 点 Proceed 或 Abort 后重发 |
| `helm upgrade` 超时 | 镜像拉不下来或探针不过 | `kubectl -n <ns> describe pod` 看 Events |

## 七、当前状态

| 环境 | Helm | 镜像 | 副本 | 说明 |
| --- | --- | --- | --- | --- |
| dev-app | revision 2 | `1.0.64` | 1/1 | dev 与 test 之间已升级过一次 |
| test-app | revision 1 | `1.0.65` | 1/1 | 首次即由 Helm 接管 |
| prod-app | revision 1 | `1.0.66` | 2/2 | 审批通过后接管，2 副本滚动完成 |

三个环境的 Deployment 与 Service 都带 `app.kubernetes.io/managed-by=Helm`，`helm history` 可查到全部 revision，回滚不再依赖备份 YAML。

**遗留**：仓库里 `deploy/deployment.yaml`、`deploy/service.yaml` 已不被流水线使用（ArgoCD 管理的是 `cicd-demo` 仓库的 `deploy/overlays/*`，与本仓库无关），确认无用后可删。

**注意**：三个命名空间都有 `ResourceQuota env-quota`，临时 Pod（比如手工冒烟容器）不声明 `resources` 会被直接拒绝，报
`failed quota: env-quota: must specify limits.cpu`。`398` 脚本里的 overrides 已经带上了。