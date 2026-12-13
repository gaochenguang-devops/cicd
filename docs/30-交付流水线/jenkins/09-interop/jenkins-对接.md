---
title: jenkins 对接
service: jenkins
type: interop
env: [all]
version: 2.592
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/jenkins/
  - scripts/jenkins/
---

# jenkins 对接

## 1 我在链路里的位置

**L4 交付中枢，链最多的一环。** 一次构建要连 6 个系统。

```
GitLab ──webhook──► Jenkins ──► SonarQube（质量门禁）
                       ├──► Harbor（推镜像）
                       ├──► Artifactory（推制品，maven）
                       ├──► Nexus（拉依赖，旧私服）
                       ├──► K8s API（部署 / 写清单）
                       └──► GitLab（回写 gitops 仓库 / 上传制品包）
```

## 2 上下游

| 方向 | 对象 | 地址 | 认证 | 断了会怎样 |
|---|---|---|---|---|
| 上游 | GitLab | `http://gitlab.corp.local` | `GITLAB_PAT` / webhook token | 无法拉代码、无法回写 |
| 上游 | Nexus | `http://nexus.corp.local:8081` | `NEXUS_ADMIN_PASS` | `mvn` 拉依赖失败 |
| 下游 | SonarQube | `https://sonar.corp.local` | `SONAR_TOKEN` | 门禁阶段红 |
| 下游 | Harbor | `harbor.corp.local` | robot 账号 | 推镜像 401 |
| 下游 | Artifactory | `http://artifactory.corp.local:8082` | `ARTIFACTORY_ADMIN_PASS` | 制品上传失败 |
| 下游 | K8s | `https://kubernetes.default.svc` | SA/kubeconfig | 部署阶段 `Forbidden` |
| 被监控 | Prometheus | `jenkins-metrics:8080/prometheus` | — | 构建指标消失 |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 入口 | `https://jenkins.corp.local` → `10.96.84.76:80` → 8080 | gateway 转发 |
| Job | `maven-demo-pipeline`（tag 发布）、`maven-sonar-gate`（MR 门禁） | 两个用途分开 |
| 触发 | **只有 GitLab webhook 带 tag**，不设定时构建 | `pollSCM` 与 `cron` 都必须关 |
| 必须关的开关 | SCM → **Lightweight checkout 取消勾选** | 否则 tag 构建 NPE |
| 存储 | hostPath `/data/jenkins`（10Gi） | 不在 Longhorn 里，单独备份 |
| 部署策略 | `Recreate` | 单副本 + RWO，不能用 RollingUpdate |

## 4 关键配置

```groovy
// 版本号只能这样产生，不许拼 BUILD_NUMBER
def ver = "${env.TAG_NAME}-${env.GIT_COMMIT.take(8)}"   // v1.2.6-c18fa270
```

```groovy
// tag 触发判定（webhook 只推 tag 时才会进）
when { tag pattern: 'v*', comparator: 'GLOB' }
```

**为什么必须关定时构建**：`pollSCM` 会在无变更时也占执行器、且在 tag 场景下抓到 `HEAD` 而非 tag，导致「同一个 commit 被构建两次、版本号却不一致」。

## 5 自检

```bash
# ① Jenkins 活着
curl -s -o /dev/null -w '%{http_code}\n' https://jenkins.corp.local/login
# 看到什么算成功：200

# ② 指标端点在（Prometheus 依赖）
curl -s -u admin:$JENKINS_ADMIN_PASS http://jenkins.corp.local/prometheus/api/v1/query?query=up | head -c 80
# 看到什么算成功：返回 JSON

# ③ 最近一次构建是不是 tag 触发
curl -s -u admin:$JENKINS_ADMIN_PASS \
  'http://jenkins.corp.local/job/maven-demo-pipeline/lastBuild/api/json?tree=actions[causes[shortDescription]],description,result'
# 看到什么算成功：causes 里是 "Started by GitLab push by ..."，不是 "Started by timer"

# ④ 凭据在不在（不打印值）
curl -s -u admin:$JENKINS_ADMIN_PASS 'http://jenkins.corp.local/credentials/store/system/domain/_/api/json?tree=credentials[id]' | head -c 300
# 看到什么算成功：列出 id，含 harbor / sonar / gitlab 相关

# ⑤ 能连 Harbor（在 Jenkins Pod 里）
kubectl -n jenkins exec deploy/jenkins -- sh -c 'curl -sk -o /dev/null -w "%{http_code}" https://harbor.corp.local/api/v2.0/health'
# 看到什么算成功：200
```

## 6 相关

- [jenkins 说明](../01-guide/jenkins-说明.md)
- [Jenkins 部署](../02-install/Jenkins部署.md)
- [CI 凭据治理](../07-config/CI凭据治理.md)
- [合并请求门禁流水线](../08-design/合并请求门禁流水线.md)
- [流水线与制品对接](../../../70-关联与对接/interop/07-config/流水线与制品对接.md)
- [sonarqube 对接](../../sonarqube/09-interop/sonarqube-对接.md)
- [harbor 对接](../../harbor/09-interop/harbor-对接.md)
- [argocd 对接](../../argocd/09-interop/argocd-对接.md)
