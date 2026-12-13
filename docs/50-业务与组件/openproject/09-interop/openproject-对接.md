---
title: openproject 对接
service: openproject
type: interop
env: [all]
version: 15.0
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/openproject/
---

# openproject 对接

## 1 我在链路里的位置

**L6 业务系统，接的东西最多。** 登录靠 keycloak+ldap，代码靠 gitlab，构建靠 jenkins，消息靠邮件。

```
用户 ──► openproject.corp.local ──► web（3 组件：web/worker/cron）
                                      ├── postgres（业务数据）
                                      ├── memcached（会话/缓存）
                                      ├── keycloak（OIDC 登录）
                                      ├── openldap（人员来源，与 KC 同源）
                                      ├── gitlab（仓库关联）
                                      └── jenkins（构建状态回显）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 认证 | 断了会怎样 |
|---|---|---|---|---|
| 上游 | postgres | 5432 | 内嵌 | 全站 500 |
| 上游 | memcached | 11211 | 无 | 登录态丢失、变慢 |
| 上游 | keycloak | HTTPS 443 | client `openproject` | 无法登录 |
| 上游 | openldap | LDAP 389 | admin DN | 只能登录本地 admin |
| 上游 | gitlab | HTTPS 443 | `GITLAB_PAT` | 仓库/提交不显示 |
| 上游 | jenkins | HTTP 8080 | API token | 构建状态不更新 |
| 下游 | 用户 | HTTPS | OIDC | — |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 入口 | `https://openproject.corp.local` → `10.100.174.45:80` | → 8080 |
| 组件 | `web`（多副本可）+ `worker`（后台任务）+ `cron`（定时） | **cron 只能 1 副本** |
| 存储 | pg 5Gi + assets 4Gi（SC local，属主 999） | assets 属主错了附件全部 404 |
| 人员来源 | **只能来自 LDAP**（经 Keycloak 联邦同源） | 本地建号不参与同步 |

**`cron` 不能多副本**：它跑的是「每日汇总、提醒、清理」这类定时作业，多副本会重复执行（重复发邮件、重复删）。`web` 可以多副本，`cron` 必须 1。

## 4 关键配置

```yaml
# 关键环境变量（少一个就登录失败或附件坏）
OPENPROJECT_HTTPS: "true"                     # 反代后必须，否则重定向循环
OPENPROJECT_HOST__NAME: openproject.corp.local
OPENPROJECT_RAILS__RELATIVE__URL__ROOT: ""    # 挂在根路径就留空
OPENPROJECT_OPENID__CONNECT__ISSUER: https://keycloak.corp.local/realms/corp
OPENPROJECT_OPENID__CONNECT__CLIENT__IDENTIFIER: openproject
OPENPROJECT_OPENID__CONNECT__CLIENT__SECRET: <secret>
```

## 5 自检

```bash
# ① 站点活着
curl -sk -o /dev/null -w '%{http_code}\n' https://openproject.corp.local/login
# 看到什么算成功：200

# ② web 能连数据库
kubectl -n openproject logs deploy/openproject-web --tail=30 | grep -iE 'PG::|database'
# 看到什么算成功：无 "could not connect"

# ③ worker 在跑（不是 CrashLoop）
kubectl -n openproject get pod -l app=openproject-worker
# 看到什么算成功：Running，重启次数不持续增长

# ④ cron 只有一个副本
kubectl -n openproject get deploy openproject-cron -o jsonpath='{.spec.replicas}'
# 看到什么算成功：1

# ⑤ assets 属主正确
kubectl -n openproject exec deploy/openproject-web -- ls -ld /var/openproject/assets
# 看到什么算成功：属主 999（app 用户），否则附件 404

# ⑥ OIDC 回调可达（不实际登录）
curl -sk -o /dev/null -w '%{http_code}\n' https://openproject.corp.local/auth/openid_connect
# 看到什么算成功：302 到 keycloak
```

## 6 相关

- [openproject 说明](../01-guide/openproject-说明.md)
- [OpenProject 部署与集成](../02-install/OpenProject部署与集成.md)
- [OpenProject 使用手册](../03-usage/openproject-使用手册.md)
- [身份与账号对接](../../../70-关联与对接/interop/07-config/身份与账号对接.md)
- [keycloak 对接](../../../20-入口与安全/keycloak/09-interop/keycloak-对接.md)
