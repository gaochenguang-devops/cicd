---
title: SonarQube 是什么
service: sonarqube
type: guide
env: [dev, test, prod]
version: 10.7
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/sonarqube/
---

# SonarQube 是什么

## 1. 一句话

**代码质量门禁**：流水线在打镜像之前先跑一次扫描，把「重复率高 / 有严重 bug / 有安全漏洞 / 覆盖率太低」这几种情况**卡住**，不让它往下走。

它的价值不是「给建议」，而是**能拦住发布**。只要门禁是 `FAILED`，后面构建镜像那一步根本不会执行。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 阻塞质量问题进入生产 | 不做镜像漏洞扫描（那是 Harbor Trivy） |
| 统一 26 种语言的规则集 | 不做运行时安全（那是网络策略/审计） |
| 技术债量化（如「还 3 小时修完」） | 不做性能测试（那要压测） |
| MR 页面显示检查结果 | 不做代码托管 |

**和 Trivy 的分工**：Sonar 看**源码**，Trivy 看**镜像里的系统包**。两者都过才算通过。

## 3. 在你这套环境里长什么样

```
Jenkins 流水线 ④
   │ mvn sonar:sonar -Dsonar.projectKey=com.corp:maven-demo
   │ + sonar-scanner 调 qualitygate API
   ▼
SonarQube（ns sonar，10.7-community）
   ├── sonarqube（主服务，PVC 10Gi）
   └── sonar-db（PostgreSQL 16，PVC 5Gi）
   │
   ▼ 门禁判定
PASSED → 继续 ⑤ 构建镜像
FAILED → 流水线失败，控制台红
```

| 项 | 值 |
|---|---|
| 版本 | `sonarqube:10.7-community` |
| 命名空间 | `sonar` |
| 入口 | `https://sonar.corp.local` |
| 管理员 | `admin` / `.env` 的 `SONAR_ADMIN_PASS` |
| Token | `.env` 的 `SONAR_TOKEN` |
| 项目 key | `com.corp:maven-demo` |
| 存储 | `sonarqube-data` 10Gi、`sonarqube-pg` 5Gi、`sonarqube-extensions` 1Gi |

**Community 版的限制**：没有分支分析（只能分析默认分支）、没有 PR 装饰（MR 上的评论要靠 Jenkins 回写）、没有多分支质量门禁。

## 4. 必须知道的 4 个概念

**Project Key**：项目唯一标识，本环境是 `com.corp:maven-demo`。**写错就等于每次都在新建一个空项目**，指标永远是 0。

**Quality Gate（质量门禁）**：一组条件的集合，默认叫 `Sonar way`。常用条件：

| 条件 | 默认阈值 | 含义 |
|---|---|---|
| New code: Coverage | ≥ 80% | 新代码测试覆盖率 |
| New code: Duplicated lines | ≤ 3% | 新代码重复率 |
| New code: Maintainability rating | A | 技术债等级 |
| New code: Reliability rating | A | bug 等级 |
| New code: Security rating | A | 漏洞等级 |
| Overall: Blocker issues | 0 | 阻塞问题 |

**New Code（新代码）**：门禁默认只看「新代码」，不是全量。**这是最容易误解的一点**——老代码一堆问题不影响新提交过门禁。

**Technical Debt（技术债）**：把「修复需要多久」折算成时间（如 `2h 30min`）。用来排优先级，不是用来卡门禁。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Jenkins | 调用方（扫描 + 查门禁结果） |
| Nexus | Maven 依赖来源 |
| Keycloak | 登录（OIDC） |
| Artifactory | 一起部署，见 `02-install/Sonar与Artifactory.md` |
| GitLab | MR 门禁流水线把结果写回合并请求页 |
| Harbor | 分工上文已述 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| Web UI | `https://sonar.corp.local` |
| 项目页 | `https://sonar.corp.local/dashboard?id=com.corp%3Amaven-demo` |
| 某次扫描的问题 | 项目页 → `Issues` |
| 门禁结果 API | `GET /api/qualitygates/project_status?projectKey=com.corp:maven-demo` |
| Token 管理 | `My Account → Security` |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 流水线报 `Project not found` | `sonar.projectKey` 与 Sonar 上不一致 |
| 门禁一直 `FAILED` 且指标全是 0 | 扫描没真跑（覆盖率文件路径错） |
| 扫描超时 | 项目太大 / 只扫 `target/` 没排除 |
| UI 打不开 | `sonarqube` Pod 起不来（ES 内嵌，要求 `vm.max_map_count`） |
| 登录 500 | Keycloak client 配置 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么看报告、怎么改门禁 | [`03-usage/sonarqube-使用手册.md`](../03-usage/sonarqube-使用手册.md) |
| 部署与接入 Keycloak | [`02-install/Sonar与Artifactory.md`](../02-install/Sonar与Artifactory.md) |
| MR 门禁怎么接 | [`../jenkins/08-design/合并请求门禁流水线.md`](../../jenkins/08-design/合并请求门禁流水线.md) |
| 回退 | [`05-rollback/SonarQube-回退.md`](../05-rollback/SonarQube-回退.md) |
