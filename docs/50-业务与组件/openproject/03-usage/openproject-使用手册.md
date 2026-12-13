---
title: OpenProject 使用手册
service: openproject
type: usage
env: [dev, test, prod]
version: 15.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/openproject/
---

# OpenProject 使用手册

> 从「第一次登录」到「每天用它干活」，加上「它不动了怎么办」。

## 1. 开始之前

```bash
kubectl -n openproject get pod
# 期望：web / worker / cron / db / cache 全部 Running
curl -sk -o /dev/null -w '%{http_code}\n' https://openproject.corp.local/health_checks/default   # 200
```

**判据**：健康检查 200。这是 OpenProject 自带的 deep check（会连 DB），比 `/` 返回 200 更可信。

**登录**：`https://openproject.corp.local` → `Sign in with Keycloak` → 用 LDAP 的账号密码。

**首次登录看不到项目**：正常。**项目要管理员先建，再把你加进去。** 直接找管理员要「项目 + 角色」。

## 2. 第一次上手：建项目 → 建任务 → 分配（8 分钟）

### 第 1 步：建项目（管理员）

`/projects` → `+ Project`：

| 字段 | 填什么 | 作用 |
|---|---|---|
| Name | 如 `cicd 平台` | 显示名 |
| Identifier | 如 `cicd` | URL 里的短名，**建了不能改** |
| Parent | 留空或选上级 | 决定层级 |
| Modules | 勾 `Work packages`、`Gantt`、`Calendar` | 没勾的功能在项目里看不到 |

**判据**：创建后 URL 是 `/projects/cicd`。

### 第 2 步：加成员并给角色

项目 → `Members` → `+ Member`：

| 字段 | 填什么 |
|---|---|
| Name | 从 LDAP 搜人（输入姓或名） |
| Roles | `Manager`（能管项目）/ `Member`（能干活）/ `Reader`（只看） |

**判据**：成员列表里出现该人，角色正确。

**注意**：**人是 LDAP 来的，OpenProject 里不能新建人**。搜不到说明 LDAP 里没有或同步没跑。

### 第 3 步：建工作包（任务）

项目 → `Work packages` → `+ Create`：

| 字段 | 填什么 | 作用 |
|---|---|---|
| Type | `Task` / `Bug` / `Feature` | 决定工作流和必填字段 |
| Subject | 一句话标题 | 列表里显示这行 |
| Assignee | 从成员选 | 谁负责 |
| Start / Finish date | 日期 | 甘特图靠它画 |
| Estimated time | 如 `8h` | 工时预估 |
| Description | 详细说明 | 支持 Markdown |

**判据**：`Work packages` 列表里能看到，`Gantt` 视图里出现一条条。

### 第 4 步：关联代码提交

在 commit message 里写工单号：

```bash
git commit -m "fix: 修复订单金额计算错误

Refs #12"
```

**判据**：OpenProject 的 work package #12 的 `Activity` 里出现这条提交（需要 GitLab 集成已配）。

**注意**：`Refs #12` 只关联、`Closes #12` 会关单。别乱用 `Closes`。

## 3. 日常任务

### 任务 A：看我这周要干什么

`/my/page` → `Work packages assigned to me` 模块。

或直接用 API：

```bash
curl -s -u apikey:$OPENPROJECT_API_TOKEN \
  "https://openproject.corp.local/api/v3/work_packages?filters=%5B%7B%22assignee%22%3A%7B%22operator%22%3A%22%3D%22%2C%22values%22%3A%5B%22me%22%5D%7D%7D%2C%7B%22status%22%3A%7B%22operator%22%3A%22o%22%2C%22values%22%3A%5B%5D%7D%7D%5D" \
  | jq -r '._embedded.elements[] | "#\(.id) \(.subject) [\(.status.title)]"'
```

**判据**：列出所有未关闭且指派给你的工作包。

### 任务 B：记工时

工作包 → `Time and costs` 标签 → `+ Log time`：

| 字段 | 填什么 |
|---|---|
| Date | 干的哪天 |
| Hours | 用了多少小时 |
| Activity | `Development` / `Management` 等 |
| Comment | 干了什么 |

**判据**：`Spent time` 汇总增加。

**为什么必须记准日期**：工时报表按日期聚合，补记错日期会导致月度统计偏差，且**事后很难发现**。

### 任务 C：用 API 自动建任务（流水线联动）

```bash
curl -s -u apikey:$OPENPROJECT_API_TOKEN -X POST \
  "https://openproject.corp.local/api/v3/projects/cicd/work_packages" \
  -H 'Content-Type: application/json' -d '{
  "subject": "发布 1.0.10 上线检查",
  "type": "/api/v3/types/1",
  "status": "/api/v3/statuses/1",
  "_links": {"assignee": {"href": "/api/v3/users/1"}}
}' | jq -r '.id'
```

**成功标志**：返回数字 ID。

**用途**：CI 每次发版自动建一条「上线检查」任务，避免靠人记。

### 任务 D：让 Gantt 图正常显示

Gantt 要求工作包有 `startDate` 和 `dueDate`。缺一个就不显示。

```bash
curl -s -u apikey:$OPENPROJECT_API_TOKEN -X PATCH \
  "https://openproject.corp.local/api/v3/work_packages/12" \
  -H 'Content-Type: application/json' -d '{"startDate":"2026-12-15","dueDate":"2026-12-20"}'
```

**判据**：Gantt 里出现该任务的时间条。

### 任务 E：收不到邮件通知

**90% 是 `worker` 的问题，不是邮件服务器**：

```bash
kubectl -n openproject get pod | grep worker
kubectl -n openproject logs deploy/openproject-worker --tail=50 | grep -iE 'mail|error'
```

| 现象 | 原因 | 修法 |
|---|---|---|
| worker 不在 Running | 崩了 | 看 logs，常见是 DB 连不上 |
| 日志无 `mail` | 没人触发 | 通知是异步的，等 1~2 分钟 |
| `Connection refused` 到 SMTP | SMTP 配置错 | 查 `SMTP_ADDRESS` |
| 队列堆积 | worker 太少 | 扩副本（注意 cron 只能 1 个） |

**手动触发一次测试**：

```bash
kubectl -n openproject exec deploy/openproject-web -- \
  bundle exec rails runner 'User.first.send_mail' 2>&1 | tail -5
```

### 任务 F：附件上传失败

```bash
kubectl -n openproject exec deploy/openproject-web -- ls -ld /var/openproject/assets
kubectl -n openproject exec deploy/openproject-web -- df -h /var/openproject/assets
```

**判据**：目录属主必须是 `999:999`，空间没满。

**修权限**（PVC 挂载后常见的属主错）：

```bash
kubectl -n openproject exec deploy/openproject-web -- chown -R 999:999 /var/openproject/assets
```

### 任务 G：登录一直跳转 / 401

```bash
kubectl -n keycloak get pod
kubectl -n openproject logs deploy/openproject-web --tail=50 | grep -i oidc
```

| 现象 | 原因 | 修法 |
|---|---|---|
| 跳转后回登录页 | Keycloak client 的 `redirect URI` 少了 `/auth/openid_connect/callback` | 补上 |
| `invalid_client` | client secret 不匹配 | 对齐两边的 secret |
| 登录成功但 403 | 用户在 LDAP 但没加进项目 | 管理员加成员 |

## 4. 权限与角色

| 角色 | 能做什么 |
|---|---|
| Manager | 管项目、管成员、改配置 |
| Member | 建/改工作包、记工时 |
| Reader | 只看 |
| admin（系统级） | 全局配置、LDAP、Keycloak |

**组映射**（LDAP 组 → 项目角色）在 README 里有表。**改人先改 LDAP 组**，不要在 OpenProject 里手工加——下次同步会被覆盖。

## 5. 三条红线

1. **不要在 OpenProject 里建本地用户**。人员来自 LDAP，本地用户不参与同步，离职后账号还在。
2. **不要改已建项目的 Identifier**。它是 URL 的一部分，改了所有外部链接（含 GitLab、Jenkins 里的）全失效。
3. **不要让 `cron` 跑多副本**。定时作业多实例会重复执行（重复发提醒邮件、重复汇总）。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| 502 | `logs deploy/openproject-web` | DB/cache 不通 |
| 收不到邮件 | `logs deploy/openproject-worker` | worker 挂 |
| 附件失败 | `ls -ld /var/openproject/assets` | 属主错 / 满 |
| 人员搜不到 | 查 LDAP | 不在 LDAP 或未同步 |
| Gantt 空白 | 查 `startDate`/`dueDate` | 日期缺 |
| 登录循环 | Keycloak client 配置 | redirect URI |

集成细节见 [`02-install/OpenProject部署与集成.md`](../02-install/OpenProject部署与集成.md)。
