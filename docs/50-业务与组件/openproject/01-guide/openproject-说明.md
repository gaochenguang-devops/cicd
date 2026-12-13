---
title: OpenProject 是什么
service: openproject
type: guide
env: [dev, test, prod]
version: 15.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/openproject/
---

# OpenProject 是什么

## 1. 一句话

**项目与任务管理平台**：需求、任务、工时、甘特图、看板都在这里，账号走 Keycloak、人员从 LDAP 同步。

它是这套环境里**唯一的「人用的」业务系统**——其他组件都是给流水线用的。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 任务分配与进度跟踪 | 不做代码托管（那是 GitLab） |
| 甘特图 / 看板 / 工时 | 不做 CI（那是 Jenkins） |
| 与 GitLab 提交关联（提及工单号） | 不做文档库（虽然能存附件） |
| 与 Jenkins 联动（构建状态） | 不做监控 |

## 3. 在你这套环境里长什么样

```
浏览器 → openproject.corp.local
   │
   ▼ Keycloak OIDC 登录
   │ LDAP 联邦（人员/组只读同步）
   ▼
OpenProject 15（ns openproject）
   ├── web（Deployment，处理 HTTP）
   ├── worker（后台任务：邮件、导出、webhook）
   ├── cron（定时作业：提醒、汇总）
   ├── db（PostgreSQL 16，PVC 5Gi）
   └── cache（memcached，会话/缓存）
```

| 项 | 值 |
|---|---|
| 版本 | `openproject:15-slim` |
| 命名空间 | `openproject` |
| 入口 | `https://openproject.corp.local` |
| 管理员 | `admin` / `.env` 的 `OPENPROJECT_ADMIN_PASS` |
| API Token | `.env` 的 `OPENPROJECT_API_TOKEN` |
| 存储 | `openproject-pg` 5Gi、`openproject-assets` 4Gi（local，属主 999） |
| 集成 | Keycloak（SSO）、LDAP（人员）、Jenkins（构建）、GitLab（提交） |

## 4. 必须知道的 4 个概念

**Work Package（工作包）**：OpenProject 的核心对象，相当于「任务/需求/缺陷」的统一抽象。所有东西都是 work package，靠 `type` 区分。

**Project（项目）**：work package 的容器，也是权限的边界。**成员角色是项目级的**。

**Role（角色）**：`Manager` / `Member` / `Reader` 等，决定在项目里能做什么。**角色由 LDAP 组映射而来**（见 README 的组映射表）。

**`worker` 和 `cron` 为什么要单独部署**：`web` 只处理请求，邮件通知、导出 PDF、webhook 重试都由 `worker` 在后台跑。**worker 挂了不会报错，但「收不到邮件、导出一直 pending」**——这是最容易被忽略的故障。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Keycloak | 登录（`corp` realm 的 OIDC client） |
| OpenLDAP | 人员/组来源（只读） |
| Jenkins | 构建状态回写、触发 |
| GitLab | 提交信息里的工单号自动关联 |
| gateway | 入口 |
| backup | PG dump + assets 卷 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| 首页 | `https://openproject.corp.local` |
| 我的任务 | `/my/page` |
| 项目列表 | `/projects` |
| 管理 | `/admin`（需 admin） |
| API | `https://openproject.corp.local/api/v3/...`（Basic 或 Bearer） |

**登录**：点 `Sign in with Keycloak`。**不要用本地账号登录**——本地账号只是兜底，权限体系和 LDAP 不同步。

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 登录循环跳 | Keycloak client 的 redirect URI 不匹配 |
| 收不到邮件通知 | `worker` 挂了（不是 web） |
| 导出 PDF 一直 pending | 同上，`worker` |
| 附件上传失败 | `openproject-assets` 卷权限（要 999）或满了 |
| 502 | `web` 连不上 `db` 或 `cache` |
| 人员列表不更新 | LDAP 同步没跑 / 组映射错 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么建项目、分任务、看工时 | [`03-usage/openproject-使用手册.md`](../03-usage/openproject-使用手册.md) |
| 部署与四项集成 | [`02-install/OpenProject部署与集成.md`](../02-install/OpenProject部署与集成.md) |
| 升级（迁移不可逆） | [`04-upgrade/OpenProject-15.0.x升级.md`](../04-upgrade/OpenProject-15.0.x升级.md) |
| 回退 | [`05-rollback/OpenProject-回退.md`](../05-rollback/OpenProject-回退.md) |
