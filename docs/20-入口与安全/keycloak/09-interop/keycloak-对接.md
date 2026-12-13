---
title: keycloak 对接
service: keycloak
type: interop
env: [all]
version: 26.6
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/keycloak/
---

# keycloak 对接

## 1 我在链路里的位置

**L3 身份中枢。** 上游是 openldap（人从哪来）和 postgres（配置存哪）；下游是 7 个系统的登录。

```
openldap（389） ──LDAP 联邦──► keycloak（realm: corp）
                                  │ OIDC（issuer = https://keycloak.corp.local/realms/corp）
                                  ├─► argocd
                                  ├─► harbor
                                  ├─► sonarqube
                                  ├─► artifactory
                                  ├─► openproject
                                  ├─► grafana
                                  └─► rancher（可选，也可直连 LDAP）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 认证 | 断了会怎样 |
|---|---|---|---|---|
| 上游 | openldap | LDAP 389 | `cn=admin,dc=corp,dc=local` | 用户搜不到 → 新登录失败，老用户也验不过 |
| 上游 | postgres | 5432 | 本地 trust/password | Keycloak 起不来 |
| 下游 | 7 个系统 | HTTPS 443 | client_secret | 对应系统登录失败 |
| 被监控 | prometheus | 9000 `/metrics` | — | `keycloak` job DOWN |

## 3 OIDC client 与回调

| 系统 | Client ID | Redirect URI | 特殊要求 |
|---|---|---|---|
| ArgoCD | `argocd` | `https://argocd.corp.local/auth/callback` | 内置 OIDC，dex 已关 |
| Harbor | `harbor` | `https://harbor.corp.local/c/oidc/callback` | 首登自动建号，无项目权限 |
| SonarQube | `sonarqube` | `https://sonar.corp.local/oauth2/callback/sonarqube` | `sonar.auth.oidc.*` |
| Artifactory | `artifactory` | `https://artifactory.corp.local/ui/api/v1/oauth2/callback` | — |
| OpenProject | `openproject` | `https://openproject.corp.local/auth/openid_connect/callback` | 人员只能来自 LDAP |
| Grafana | `grafana` | `https://grafana.corp.local/login/generic_oauth` | 保留本地 admin 作逃生 |
| Rancher | `rancher` | `https://rancher.corp.local/verify-auth` | 也可只用 LDAP |

> Client ID 与 secret 以 Console → Clients 为准；上表是当前配置约定值，改域名时必须逐条改回调。

## 4 关键配置

```
# Console 路径
Realm settings → 常规（issuer）
User Federation → ldap：
  Connection URL: ldap://192.168.200.12:389
  Bind DN:        cn=admin,dc=corp,dc=local
  Users DN:       ou=people,dc=corp,dc=local
  Username LDAP attribute: uid
  Edit Mode:      READ_ONLY        ← 必须，否则本地改密码会与 LDAP 冲突
```

**`Edit Mode=READ_ONLY` 的意义**：Keycloak 不允许在本地改 LDAP 用户的密码；不设的话会出现「Keycloak 里改了密码但 LDAP 没变，下次登录又失败」。

## 5 自检

```bash
# ① realm 与 issuer
curl -sk https://keycloak.corp.local/realms/corp/.well-known/openid-configuration \
  | grep -o '"issuer":"[^"]*"'
# 看到什么算成功："issuer":"https://keycloak.corp.local/realms/corp"

# ② 拿到 admin token（证明自身可用）
curl -sk -X POST https://keycloak.corp.local/realms/master/protocol/openid-connect/token \
  -d client_id=admin-cli -d grant_type=password \
  -d username=admin -d "password=$KEYCLOAK_ADMIN_PASS" | grep -o '"access_token"' | head -1
# 看到什么算成功：输出 "access_token"

# ③ LDAP 联邦能不能查到用户
kcadm() { kubectl -n keycloak exec -i deploy/keycloak -- /opt/keycloak/bin/kcadm.sh "$@"; }
# 先在 Pod 内 kcadm config credentials --server http://localhost:8080 --realm master --user admin --password ...
kcadm get users -r corp -q max=3 --fields username
# 看到什么算成功：列出 LDAP 里真实存在的用户名

# ④ client 配置对不上时
kcadm get clients -r corp -q clientId=openproject --fields redirectUris
# 对比浏览器实际带过来的 redirect_uri，一字不差才通过
```

## 6 相关

- [keycloak 说明](../01-guide/keycloak-说明.md)
- [统一身份 SSO 设计](../08-design/统一身份SSO-Keycloak.md)
- [身份与账号对接](../../../70-关联与对接/interop/07-config/身份与账号对接.md)
- [openldap 对接](../../openldap/09-interop/openldap-对接.md)
