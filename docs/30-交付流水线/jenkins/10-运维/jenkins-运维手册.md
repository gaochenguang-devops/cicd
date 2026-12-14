---
title: Jenkins 运维手册
service: jenkins
type: ops
env: [dev, test, prod]
version: 2.592
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/jenkins/, pipeline/jenkins/
---

# Jenkins 运维手册

> 当前**唯一的发版通道**（8 阶段流水线：Maven 打包 → Sonar 门禁 → Kaniko 构建 → 制品 → Helm 部署）。它挂了不是"CI 不可用"，而是**所有环境都发不了版**。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| Jenkins 本体、插件、K8s Cloud agent | 流水线业务逻辑（`pipeline/` 里的共享库） |
| 4 个 job 的调度与历史 | 代码质量门禁阈值（SonarQube 侧） |
| 凭据（Credentials）与 JCasC 配置 | 镜像仓库与制品库（Harbor / Artifactory） |
| 构建缓存与磁盘 | 部署目标环境的健康（ArgoCD / Helm） |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n jenkins get pod` | `jenkins-*` 1/1 | 重启中就别发版 |
| 2 | 首页可达 | `curl -s -o /dev/null -w '%{http_code}' https://jenkins.corp.local/` | 403（匿名禁访，正常） | 5xx = 本体异常 |
| 3 | 队列积压 | 首页 → Build Queue | 0 或正在跑 | 长期 > 0 看 agent 是否够 |
| 4 | agent 在线 | Manage Nodes | `built-in` + K8s Cloud 动态 agent | agent 拉不起看 Pod 模板与镜像 |
| 5 | 磁盘 | `kubectl -n jenkins exec deploy/jenkins -- df -h /var/jenkins_home` | < 80% | 清旧构建（`discard old builds` 策略） |
| 6 | 最近构建 | `maven-demo-pipeline` 的 Last Success | 24 小时内有成功（有发版时） | 连续失败看 Console Output |

## 3. 流水线的关键约定（别破坏）

| 约定 | 原因 |
| --- | --- |
| **镜像 tag 用 `tag + commit short hash`**，不带 Jenkins 构建号 | 构建号是 Jenkins 内部概念，重跑会变；tag 才是发布语义 |
| **制品包版本同样用 tag + hash** | 与镜像对齐，便于回溯 |
| 生产发布必须过审批（邮件 + Jenkins 原生审批页） | 审批人是 `platform-admins` |
| 部署后自动校验副本数与 `/healthz`，失败自动回滚 | 避免半成品留在线上 |
| 不做定时构建 | 只有 `push tag` 才触发 webhook，防止空跑 |

## 4. 重启与重载

```bash
# 安全重启（等正在跑的构建结束再重启）
# 管理台 → Manage Jenkins → "Prepare for Shutdown"

# 强重启（会中断正在跑的构建）
kubectl -n jenkins rollout restart deploy/jenkins
kubectl -n jenkins rollout status deploy/jenkins --timeout=180s
```

| 改什么 | 生效方式 | 要不要重启 |
| --- | --- | --- |
| JCasC（`manifests/jenkins/casc/*.yaml`） | 改 CM → 重启（或 `Reload Configuration from Disk`） | 要 |
| 插件安装 | 管理台 → Plugins → 安装后重启 | 要 |
| 共享库 `platform-lib` | 下次构建自动拉取 | 不用 |
| Credentials | 管理台改，立即生效 | 不用 |

## 5. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 本体日志 | `kubectl -n jenkins logs deploy/jenkins --tail=200` |
| 单次构建 | 管理台 → Build → Console Output |
| agent 日志 | 构建页 → 节点名 → 日志 |
| 指标 | 已接 Prometheus（`jenkins_*`），看板「CI/CD 与构建」 |
| 长期归档 | stdout 进 ES，Kibana 搜 `kubernetes.container.name:jenkins` |

## 6. 日常操作

```bash
# 手工触发一次构建（不用等 push）
# 管理台 → job → Build with Parameters（如定义了 tag 参数）

# 重跑失败的 stage（Declarative 流水线）
# 构建页 → Restart from Stage

# 清理旧构建（保留最近 30 次 + 最近 90 天）
# job 配置 → Discard old builds

# 看某个 job 的最近 10 次结果
curl -s -u "$JENKINS_USER:$JENKINS_TOKEN" \
  "https://jenkins.corp.local/job/maven-demo-pipeline/api/json?tree=builds[number,result,timestamp]{0,10}" | jq
```

## 7. 容量与水位

| 项 | 当前 | 说明 |
| --- | --- | --- |
| 副本 | 1 | 单副本，重启即 CI 中断 |
| job 数 | 4 | `maven-demo-pipeline`、`maven-sonar-gate`、`nexus-publish-test`、`op-notify-test3` |
| 构建历史 | 到 #66 | 老构建会吃 PVC 空间 |
| Maven 缓存 | PVC 挂载 | 清缓存会导致下次构建变慢（要重新下依赖） |
| 内存 | 约 986 MiB | 大项目构建时 agent 内存另算 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 全部 |
| 每周 | 清旧构建；看 agent 镜像是否有新版本 |
| 每月 | 备份 `JENKINS_HOME`（job 配置 + credentials 加密文件）；清 Maven 缓存里的 snapshot |
| 每季 | 升级 Jenkins 与插件（见 `04-升级/`）；复核审批人名单 |

## 9. 变更与回退

- 改流水线：改 `pipeline/jenkins/` 里的 Jenkinsfile / 共享库 → 提交 → 下次构建生效
- 改 JCasC：改 `manifests/jenkins/casc/` → apply CM → 重启
- 回退：见 `05-回退/Jenkins-回退.md`；粗粒度回退 = 恢复 `JENKINS_HOME` 备份

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 点构建没反应 | 首页 Build Queue | agent 拉不起来（镜像拉不到 / 资源不够） |
| 构建卡在 `waitForQualityGate` | SonarQube 是否 UP | Sonar 挂了或 token 失效 |
| Kaniko 构建失败 | Console Output 搜 `error resolving` | 基础镜像拉不到（Harbor 凭据 / 网络） |
| 部署成功但 Pod 没起 | `kubectl -n <ns> get pod` | 镜像 tag 不存在 / regcred 缺失 |
| 页面 502 | `kubectl -n jenkins get pod` | 本体重启中 |
| 磁盘满 | `df -h /var/jenkins_home` | 构建历史太多，配 discard 策略 |