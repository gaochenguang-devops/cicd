---
title: Keycloak 运维手册
service: keycloak
type: ops
env: [dev, test, prod]
version: 26.6
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/keycloak/
---

# Keycloak 运维手册

> 它是全站统一登录的**唯一身份源**（realm `corp`，用户从 OpenLDAP 联邦过来）。它挂了不影响已登录的会话，但**没人能重新登录**——包括 GitLab、Jenkins、Harbor、ArgoCD、SonarQube。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| Keycloak 本体、realm、client、角色映射 | 用户与组的数据（在 OpenLDAP，见 `openldap/`） |
| 与 LDAP 的联邦配置（READ_ONLY） | 各系统的授权逻辑 |
| 数据库连接、会话、token 有效期 | 各系统的登录页样式 |
| OIDC client secret 的轮换 | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n keycloak get pod` | `keycloak-*` 1/1、`keycloak-db-*` 1/1 | CrashLoop 看 `logs --previous` |
| 2 | realm 可达 | `curl -sk https://keycloak.corp.local/realms/corp/.well-known/openid-configuration \| jq -r .issuer` | 返回 issuer URL | 404 = realm 名错或 Keycloak 没起来 |
| 3 | 登录页 | `curl -sk -o /dev/null -w '%{http_code}' https://keycloak.corp.local/realms/corp/protocol/openid-connect/auth?client_id=account` | 200 | 302 到登录表单也算正常 |
| 4 | LDAP 联邦 | 管理台 → User federation → `ldap` → **Test connection / Test authentication** | 两个都绿 | 红 = LDAP 不通或 bind 口令错 |
| 5 | 用户数 | 管理台 Users 列表右上角计数 | 与 LDAP 一致（12 人） | 数量掉 0 = 联邦同步断了 |
| 6 | 数据库 | `kubectl -n keycloak exec keycloak-db-0 -- psql -U keycloak -c 'select count(*) from user_entity;'` | 有数 | 报错看 PG 日志 |

## 3. 与 LDAP 的关系（最容易搞错的一点）

```
用户登录 → Keycloak 校验口令（bind 到 OpenLDAP，READ_ONLY）
        → 取 memberOf → 塞进 token 的 groups
        → 回调各系统 → 各系统按组授权
```

**推论**：

- 改用户密码要去 LDAP 改，Keycloak 里改不了（READ_ONLY）
- 加组/移组后，用户**必须重新登录**才拿到新 token；已登录会话仍是旧组
- Keycloak 自己也有本地用户表（`user_entity`），但对外认证走的是联邦

## 4. 配置变更怎么生效

| 改什么 | 生效方式 | 要不要重启 |
| --- | --- | --- |
| realm 设置、client、角色映射 | 管理台保存即生效 | 不用 |
| LDAP 联邦的连接参数 | 保存后点 `Sync all users` | 不用 |
| 环境变量（`KC_*`、数据库地址、hostname） | `kubectl -n keycloak rollout restart deploy keycloak` | **要** |
| 数据库口令 | 改 Secret → 重启 | **要** |

> 重启期间**登录不可用**，已登录的会话不受影响（token 未过期就继续用）。选在无人发版的时间做。

## 5. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 启动/错误 | `kubectl -n keycloak logs deploy/keycloak --tail=200` |
| 登录失败审计 | 管理台 → Sessions / Events（`LOGIN_ERROR`） |
| 数据库 | `kubectl -n keycloak logs keycloak-db-0` |
| 指标 | Keycloak 暴露 `/metrics`（如已开），Prometheus 抓 `keycloak_*`；看板「身份与登录」 |
| 日志归档 | stdout 进 ES，Kibana 搜 `kubernetes.container.name:keycloak` |

## 6. 日常操作

```bash
# 导出整个 realm（改配置前必做，比数据库备份更好用）
kubectl -n keycloak exec deploy/keycloak -- \
  /opt/keycloak/bin/kc.sh export --realm corp --dir /tmp --users realm_file
kubectl -n keycloak cp $(kubectl -n keycloak get pod -l app=keycloak -o jsonpath='{.items[0].metadata.name}'):/tmp/corp-realm.json ./corp-realm-$(date +%F).json

# 强制让所有会话失效（比如怀疑 token 泄露）
# 管理台 → Realm settings → Sessions → Logout all

# 重载 LDAP 用户（LDAP 侧加人之后）
# 管理台 → User federation → ldap → Sync all users
```

## 7. 容量与水位

| 项 | 当前 | 说明 |
| --- | --- | --- |
| 副本 | 1 | 单副本，重启即登录中断 |
| 用户数 | 12 | 规模极小，性能不构成问题 |
| token 有效期 | access 5min / refresh 30min（默认） | 调短更安全，但会频繁刷新 |
| 数据库 | PG 16，同 ns | 数据量小，每天 dump 足够 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 3 项 |
| 每周 | 看 `LOGIN_ERROR` 事件有没有异常增长；核对用户数与 LDAP 一致 |
| 每月 | `pg_dump` 备份；导出 realm JSON 归档；检查 client secret 是否该轮换 |
| 每季 | 复核 client 的 redirect URI 白名单；复核角色映射是否符合最小权限 |

## 9. 变更与回退

- 改 realm/client：先导出 JSON，再改，改坏了用 `kc.sh import --file` 回灌
- 升级：见 `04-升级/`
- 回退：见 `05-回退/`；最直接的粗粒度回退是恢复 PG dump

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 所有系统都登不上 | `curl -sk https://keycloak.corp.local/realms/corp/.well-known/openid-configuration` | Keycloak 挂了 / PG 挂了 |
| 提示"用户名或密码错误"但 LDAP 能登 | 管理台 Test authentication | 联邦 bind 口令错，或用户不在同步范围 |
| 登录成功但没权限 | 看 token 里的 `groups` | LDAP 组没同步 / 各系统映射规则没配 |
| 重定向循环 | 看 client 的 Valid redirect URIs | 回调地址与实际访问域名不一致 |
| 502 | `kubectl -n keycloak get pod` | Pod 未就绪，网关后端连不上 |