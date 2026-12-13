---
title: jenkins 总览
service: jenkins
type: design
env: [all]
version: 2.592
status: active
owner: 高晨光
updated: 2026-12-13
---

# jenkins

入口：`https://jenkins.corp.local`　｜　命名空间：`jenkins`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 2.592（`jenkins:2.592-jdk25`） |
| 部署清单 | `manifests/jenkins/` |
| 依赖 | Keycloak OIDC、Harbor、GitLab、K8s API（agent Pod） |
| 备份覆盖 | 见 `10-平台基础/backup/08-design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 单副本 `Recreate`，`JENKINS_HOME` 在 PVC `jenkins-home` 10Gi（宿主机 `/data/jenkins`） |

## 文档索引

### 说明（01-guide/）

- [jenkins-说明](01-guide/jenkins-说明.md) — 12 阶段流水线、只有 tag 触发、共享库结构

### 使用（03-usage/）

- [jenkins-使用手册](03-usage/jenkins-使用手册.md) — 发一版、逐阶段看什么、点生产审批与制品确认

### 安装部署（02-install/）

- [Jenkins部署](02-install/Jenkins部署.md) — 浏览器 ──► NodePort 30088 ──► Service jenkins ──► Pod (jenkins ns)

### 配置说明（07-config/）

- [CI凭据治理](07-config/CI凭据治理.md) — 已在任务描述里写死定位（实测写入成功）：
- [Jenkins集成SonarQube](07-config/Jenkins集成SonarQube.md) — 开发者 push → Jenkins 拉代码 → mvn clean verify（编译+单测）

### 设计文档（08-design/）

- [合并请求门禁流水线](08-design/合并请求门禁流水线.md) — 开发 push 分支 → 提 MR
- [流水线安全与构建监控](08-design/流水线安全与构建监控.md) — helm list -A | grep harbor          # harbor 1.19.4 / 2.15.4, ns harbor
- [CI-CD流水线](08-design/CI-CD流水线.md) — 本文前 8 节记录 Harbor / Runner / 清单这套底座怎么搭起来（这部分至今未变），第 4、6、8 节已按当前 4 stage 流…
- [Helm部署与八阶段流水线](08-design/Helm部署与八阶段流水线.md) — 冒烟响应体（398-verify-helm-deploy.sh 集群内实测）：
- [Jenkins流水线](08-design/Jenkins流水线.md) — 一次成功构建的实际产出（build #6）：
- [Jenkins主导CI-CD方案](08-design/Jenkins主导CI-CD方案.md) — 映射写死在共享库 deployService.groovy 的 envMap 里：传错值直接报错，避免"手滑把测试包打到生产"。

### 版本升级（04-upgrade/）

- [Jenkins-2.592.x升级](04-upgrade/Jenkins-2.592.x升级.md) — 线内 patch 升级；Recreate 单副本必停机，plugins/ 在 PVC 上不随镜像走，回退要镜像+插件同批退

### 回退方案（05-rollback/）

- [Jenkins-回退](05-rollback/Jenkins-回退.md) — 难点在 JENKINS_HOME：插件升级单向，回退必须镜像+插件+配置同批回；含 /data/jenkins 备份与恢复命令

### 关联与对接（09-interop/）

- [jenkins-对接](09-interop/jenkins-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

