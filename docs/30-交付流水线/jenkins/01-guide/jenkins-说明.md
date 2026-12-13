---
title: Jenkins 是什么
service: jenkins
type: guide
env: [dev, test, prod]
version: 2.592
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/jenkins/
---

# Jenkins 是什么

## 1. 一句话

**流水线执行器**：开发打一个 tag、推送到 GitLab，Jenkins 被 webhook 拉起，自动完成「拉代码 → 单测 → 编译 → 打包 → Sonar 扫描 → 构建镜像 → 推 Harbor → 等审批 → 部署 → 打制品包上传」。

它是这套环境里**唯一会自动跑起来的东西**，其他组件都是被它调用的。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 一条 tag 触发全链路（12 个阶段） | 不做代码托管（那是 GitLab） |
| 质量门禁（单测 + Sonar + Trivy） | 不做镜像存储（那是 Harbor） |
| 生产发布人工审批 | 不做持续同步（那是 ArgoCD） |
| 制品包打包与上传（含 md5） | 不做多环境编排（靠 ArgoCD + Helm） |

## 3. 在你这套环境里长什么样

```
开发 git tag v1.0.9 && git push --tags
   │
   ▼ GitLab webhook（只监听 tag_push 事件）
Jenkins（ns jenkins，2.592-jdk25）
   ├── ① 拉代码（lightweight=false，因为 tag 下 lightweight 会 NPE）
   ├── ② mvn test（单测 8 个用例）
   ├── ③ mvn package（编译打包）
   ├── ④ Sonar 扫描 + 质量门禁（com.corp:maven-demo）
   ├── ⑤ Kaniko 构建镜像 → 推 harbor.corp.local/apps/maven-demo:<tag>-<sha8>
   ├── ⑥ 轮询 Trivy 结果，Critical>0 失败
   ├── ⑦ Helm 部署到 dev/test
   ├── ⑧ 生产：邮件审批（input）
   ├── ⑨ 制品确认（⏸ 醒目提示，30 分钟超时）
   └── ⑩ 打 release 包 → 上传 GitLab Generic Package
```

| 项 | 值 |
|---|---|
| 版本 | `library/jenkins:2.592-jdk25` |
| 命名空间 | `jenkins` |
| 部署形态 | Deployment 单副本，`Recreate`（hostPath 不能双挂） |
| 存储 | PVC `jenkins-home` 10Gi → 宿主机 `/data/jenkins` |
| 入口 | `https://jenkins.corp.local` |
| 登录 | Keycloak OIDC + 本地 admin 兜底 |
| 触发方式 | **只有 tag push**，没有定时构建，也不响应普通 push |
| 版本号规则 | `tag + commit sha8`（如 `1.0.9-c18fa270bb5e`），**不含构建号** |
| 制品下载 | `https://gitlab.corp.local/.../packages/generic/...` |

## 4. 必须知道的 5 个概念

**Job / Pipeline**：一个可执行的流水线定义。本项目是 `demo-maven`，用 Jenkinsfile + 共享库。

**Shared Library（共享库）**：把重复步骤（`mavenPackage`、`deployService`、`buildReleasePackage` 等）抽成 `vars/*.groovy`，所有流水线共用。改一处，全部生效。

**Agent**：真正跑步骤的地方。本环境用 K8s 动态 Pod（`ci-deployer` ServiceAccount），跑完即删。

**input（人工审批）**：流水线停在某一步等人点「继续」。生产发布和制品确认都是这种。

**JENKINS_HOME**：Jenkins 的全部状态（job 配置、插件、构建历史、凭据）。它在 PVC 上，**升级镜像不会重置它，但插件会跟着走**——这是回退的难点。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| GitLab | 代码源 + webhook 触发 + 制品包存储 |
| Harbor | 镜像推送目标 + Trivy 扫描结果查询 |
| SonarQube | 质量门禁 |
| Nexus | Maven 依赖代理（`settings.xml` 的 `mirrorOf=*`） |
| K8s | agent Pod 运行环境 + 部署目标 |
| ArgoCD | 部署的另一条路径（Helm 直连 or ArgoCD 同步） |
| Keycloak | 登录 |
| backup | `JENKINS_HOME` 必须整体备份，否则回退无路 |

## 6. 从哪进去

`https://jenkins.corp.local` → Keycloak 登录（或 `admin` + `.env` 的 `JENKINS_ADMIN_PASS`）。

关键页面：

| 页面 | 路径 |
|---|---|
| 流水线列表 | 首页 |
| 某次构建 | `job/demo-maven/<构建号>/console` |
| 凭据管理 | `/manage/credentials/` |
| 插件管理 | `/manage/pluginManager/` |
| 共享库配置 | `/manage/configure/` → Global Pipeline Libraries |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 推了 tag 但没触发 | GitLab webhook 是否只开了 `tag_push_events`；tag 是否匹配 `^v?\d+(\.\d+)+-...$` |
| 构建卡在「等待 agent」 | K8s agent Pod 起不来（镜像/资源/ServiceAccount） |
| Sonar 门禁一直红 | 看 Sonar 项目页的具体指标，不是 Jenkins 的问题 |
| 镜像推不上去 | Harbor robot 密码过期 / 项目不存在 |
| 生产审批不出现 | 分支/tag 判断逻辑没命中，看控制台阶段列表 |
| 制品确认看不到 | 阶段名带 `⏸` + 邮件主题 `【待确认·制品包】`，控制台有框线大字 |
| 登录 500 | Keycloak client 配置 / `JENKINS_URL` 不对 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么触发、怎么看构建、怎么重跑 | [`03-usage/jenkins-使用手册.md`](../03-usage/jenkins-使用手册.md) |
| 从零安装、插件清单 | [`02-install/Jenkins部署.md`](../02-install/Jenkins部署.md) |
| 12 个阶段各自干什么 | [`08-design/Helm部署与八阶段流水线.md`](../08-design/Helm部署与八阶段流水线.md) |
| MR 门禁流水线怎么配 | [`08-design/合并请求门禁流水线.md`](../08-design/合并请求门禁流水线.md) |
| 凭据怎么管 | [`07-config/CI凭据治理.md`](../07-config/CI凭据治理.md) |
| 升级的坑（插件单向） | [`04-upgrade/Jenkins-2.592.x升级.md`](../04-upgrade/Jenkins-2.592.x升级.md) |
