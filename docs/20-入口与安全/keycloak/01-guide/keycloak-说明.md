---
title: Keycloak 是什么
service: keycloak
type: guide
env: [dev, test, prod]
version: 26.6
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/keycloak/
---

# Keycloak 是什么

## 1. 一句话

**统一登录中心（SSO）**：用户在 Keycloak 登录一次，就能进 Jenkins、ArgoCD、Harbor、GitLab、Grafana 等所有接了它的系统，不用每个系统单独记密码。

账号本身**不存 Keycloak**，而是存在 `openldap`（podman 容器）里——Keycloak 通过 LDAP 联邦去读，所以「加人 / 改密码 / 停用」都在 LDAP 侧做。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 一次登录进多个系统（OIDC SSO） | 不提供 VPN / 网络层访问控制 |
| 统一的用户目录（来自 LDAP） | 不管各系统内部的细粒度权限（Jenkins 的 job 权限还得在 Jenkins 配） |
| 集中发 token、集中登出 | 不做 MFA（当前未启用） |
| 应用接入只改配置不改代码 | 不能替代 LDAP 本身（它只是 LDAP 的「前端」） |

## 3. 在你这套环境里长什么样

```
用户浏览器
   │ ① 打开 https://jenkins.corp.local
   ▼
Jenkins ──② 重定向到 https://keycloak.corp.local/realms/corp/... ──► Keycloak（26.6）
                                                                        │ ③ 校验账号
                                                                        ▼
                                                                    openldap（podman，:389）
   │ ④ 回跳带 code → Jenkins 换 token → 登录成功
```

| 项 | 值 |
|---|---|
| 版本 | `library/keycloak:26.6`（Quarkus 发行版） |
| 命名空间 | `keycloak` |
| 数据库 | `postgres:16`，PVC `keycloak-pg` 5Gi |
| 入口 | `https://keycloak.corp.local`（经 gateway） |
| Realm | `corp`（唯一在用的 realm，`master` 只管 Keycloak 自己） |
| 用户来源 | LDAP 联邦 → `openldap`（`ldap://<host>:389`，Users DN `ou=people,dc=corp,dc=local`） |
| 已接入的应用 | GitLab、ArgoCD、Harbor、Jenkins（4 个 OIDC client） |

## 4. 必须知道的 4 个概念

**Realm（领域）**：一套独立的用户/客户端/角色的命名空间。本环境用 `corp`，`master` 只用来管 Keycloak 自己。**配错 realm 是最常见的「配了没生效」原因**——左上角下拉框要确认是 `corp`。

**Client（客户端）**：每个接入的应用就是一个 client，有 `Client ID` 和 `Client Secret`。`Redirect URI` 必须精确匹配，多一个斜杠都会被拒。

**Federation（联邦）**：Keycloak 不存密码，而是「代理」到 LDAP 验证。所以 Keycloak 里的用户是**只读同步**的，不能在 Keycloak 里改密码。

**Token（令牌）**：登录成功后 Keycloak 发一个 JWT，里面带用户身份和角色。应用拿它认人。有效期默认 5 分钟 access token + 30 分钟 SSO session。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| openldap | 唯一的用户来源；LDAP 挂了所有人都登不上 |
| PostgreSQL | 存 realm 配置、client、session；挂了 Keycloak 起不来 |
| gateway | 入口；`keycloak.corp.local` 必须解析到 VIP |
| Jenkins / ArgoCD / Harbor / GitLab | 消费方，client secret 配错就登录失败 |
| Grafana / Rancher / Kiali / OpenProject | 这几家**没接** Keycloak，用各自的本地账号 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| 管理控制台 | `https://keycloak.corp.local/admin/`（realm 选 `corp`） |
| 账号自助（改个人信息） | `https://keycloak.corp.local/realms/corp/account/` |
| 管理员账号 | `admin` / 见 `.env` 的 `KEYCLOAK_ADMIN_PASS` |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 所有系统都登不上 | Keycloak 或 LDAP 挂了：先开 `keycloak.corp.local` 看能不能出登录页 |
| 单个系统登不上，其他正常 | 那个系统的 client 配错（redirect URI / secret） |
| 提示 `Invalid username or password` | 密码在 LDAP 侧，去 LDAP 查/改 |
| 登录后立刻被踢回登录页 | 时间不同步（JWT 校验失败）或 cookie 域不对 |
| 管理控制台进不去 | 用 `master` realm 的 admin；`corp` realm 里没有 admin 权限 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么加人、建 client、排登录失败 | [`03-usage/keycloak-使用手册.md`](../03-usage/keycloak-使用手册.md) |
| 为什么这么设计、LDAP 组怎么映射角色 | [`08-design/统一身份SSO-Keycloak.md`](../08-design/统一身份SSO-Keycloak.md) |
| LDAP 侧怎么加用户 | [`../../20-入口与安全/openldap/03-usage/openldap-使用手册.md`](../../../20-入口与安全/openldap/03-usage/openldap-使用手册.md) |
