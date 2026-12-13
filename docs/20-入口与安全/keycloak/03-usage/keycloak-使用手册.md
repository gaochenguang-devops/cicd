---
title: Keycloak 使用手册
service: keycloak
type: usage
env: [dev, test, prod]
version: 26.6
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/keycloak/
---

# Keycloak 使用手册

> 分两种角色写：**管理员**（配 client、查问题）和**普通用户**（登录、改密码）。先看 §1 判断你是哪种。

## 1. 开始之前

| 我要做 | 去哪 | 账号 |
|---|---|---|
| 登录 Jenkins / ArgoCD / Harbor | 直接开对应域名，点「用 Keycloak 登录」 | 你的 LDAP 账号 |
| 改自己的密码 | `https://ldapadmin.corp.local` | 你的 LDAP 账号 |
| 加人 / 建 client / 查故障 | `https://keycloak.corp.local/admin/`，realm 选 `corp` | `admin` + `.env` 的 `KEYCLOAK_ADMIN_PASS` |

**先确认一件事**：Keycloak 里看到的用户是 LDAP 同步过来的，**只读**。在 Keycloak 里点「Reset password」会报错——改密码必须去 LDAP。

## 2. 第一次上手：管理员 5 分钟看懂控制台

### 第 1 步：登录并选对 realm

打开 `https://keycloak.corp.local/admin/`，用 `admin` 登录。**左上角下拉框必须切到 `corp`**，默认可能是 `master`。

**看到什么**：左侧菜单 `Manage` 组下有 `Clients`、`Users`、`Groups`、`Sessions`。

### 第 2 步：看现有 client

`Clients` → 列表应看到 `gitlab`、`argocd`、`harbor`、`jenkins`。

**判据**：每个 client 的 `Valid redirect URIs` 必须精确等于应用的回调地址（例如 `https://jenkins.corp.local/securityRealm/finishLogin`）。多一个 `/`、少一个 `s`，登录都会失败。

### 第 3 步：看用户是不是同步进来了

`Users` → 搜索框输一个 LDAP 里存在的用户名 → 能看到即同步正常。

**判据**：用户列表里能看到人，说明 LDAP 联邦是通的。看不到就先查 §6 的「LDAP 连不上」。

### 第 4 步：看谁在线

`Sessions` → 列出当前所有活跃 SSO 会话，带 IP 和登录时间。

**用途**：怀疑账号被盗时，在这里直接 `Logout` 踢掉。

## 3. 日常任务

### 任务 A：新增一个接入应用（以 demo-app 为例）

1. `Clients` → `Create client`
2. **General**：`Client type` = `OpenID Connect`，`Client ID` = `demo-app`
3. **Capability**：`Client authentication` = **On**（要 secret），`Standard flow` = On
4. **Login settings**：`Valid redirect URIs` = `https://demo.corp.local/*`，`Web origins` = `https://demo.corp.local`
5. `Save` → 进 `Credentials` 页签 → 复制 `Client secret`

**成功标志**：`Clients` 列表出现 `demo-app`，`Credentials` 页能看到 secret。

把 secret 交给应用方，让他们配到自己的环境变量里。**secret 不要写进文档、不要提交 Git**。

### 任务 B：给用户加角色（LDAP 组映射）

本环境用的是「LDAP 组 → Keycloak 角色」映射，不在 Keycloak 里手工加人。

1. `User Federation` → `ldap` → `Mapper` 页签
2. 找到 `group-mapper`，确认 `Group DN` 和 `LDAP Groups DN` 正确
3. 要加权限 → 去 LDAP 把人加进对应组（`ou=groups` 下）
4. 回到 Keycloak → `User Federation` → `ldap` → 点 **`Sync all users`**

**成功标志**：目标用户的 `Role mapping` 页签里出现新角色（可能要重新登录才生效，因为 token 是登录时签发的）。

### 任务 C：用户登录失败，三步定位

```bash
# ① Keycloak 起来了吗
curl -sk -o /dev/null -w '%{http_code}\n' https://keycloak.corp.local/realms/corp/.well-known/openid-configuration
#   期望 200；000 → Keycloak 挂了或 gateway 不通

# ② LDAP 通吗（从 Keycloak Pod 里打）
kubectl -n keycloak exec deploy/keycloak -- sh -c 'echo > /dev/tcp/<LDAP_IP>/389 && echo ldap-ok'

# ③ 看 Keycloak 日志里那一次登录
kubectl -n keycloak logs deploy/keycloak --tail=200 | grep -iE 'failed|invalid|error' | tail -20
```

对应关系：

| 日志关键字 | 含义 | 修法 |
|---|---|---|
| `invalid_redirect_uri` | client 的 URI 不匹配 | 改 client 的 Valid redirect URIs |
| `invalid_client` / `invalid_client_credentials` | secret 错 | 重新复制 secret 给应用 |
| `LDAP error` / `ConnectException` | LDAP 连不上 | 查 openldap 容器 |
| `Account is disabled` | LDAP 里账号被禁用 | LDAP 侧启用 |
| `invalid_grant` | code 过期或被复用 | 重试登录，别刷新旧页面 |

### 任务 D：踢掉某个用户的所有会话

`Sessions` → 搜用户名 → 点 `Logout`。

**什么时候用**：账号疑似泄露、员工离职、改了密码但旧会话还在。

命令行等价：

```bash
# 需要 admin token
TOKEN=$(curl -sk -d 'client_id=admin-cli' -d 'username=admin' -d "password=$KEYCLOAK_ADMIN_PASS" \
  -d 'grant_type=password' https://keycloak.corp.local/realms/master/protocol/openid-connect/token | jq -r .access_token)
curl -sk -H "Authorization: Bearer $TOKEN" https://keycloak.corp.local/admin/realms/corp/users?username=<用户名> | jq '.[].id'
```

### 任务 E：备份 / 恢复 realm 配置

```bash
# 导出（只导配置，不含用户，用户本来就在 LDAP）
kubectl -n keycloak exec deploy/keycloak -- /opt/keycloak/bin/kc.sh export \
  --realm corp --file /tmp/corp-realm.json --users skip
kubectl -n keycloak cp <pod>:/tmp/corp-realm.json ./corp-realm-$(date +%F).json
```

**成功标志**：文件几百 KB，`jq .clients | length` 为 4 左右。

恢复：`kc.sh import --file /tmp/corp-realm.json`，**要在启动参数里加 `--import-realm` 或重启时挂到 `/opt/keycloak/data/import`**，运行中不能热导。

### 任务 F：查 Keycloak 自己占多少资源

```bash
kubectl -n keycloak top pod
kubectl -n keycloak get pvc
```

**判据**：内存长期 > 1Gi 要留意；`keycloak-pg` 使用率 > 80% 需要清理旧 session（`Sessions` 页批量登出，或配 session 过期时间）。

## 4. 权限与角色

| 角色 | 在哪 | 能做什么 |
|---|---|---|
| `admin`（master realm） | Keycloak 内置 | 管所有 realm、所有 client |
| `realm-admin`（corp） | 可分配 | 只管 `corp` 的用户/client |
| 业务角色 | LDAP 组映射 | 各应用自己解释（如 Jenkins 的 `admins`） |
| 普通用户 | LDAP | 只能登录、改自己信息 |

## 5. 三条红线

1. **不要在 Keycloak 里改用户密码或删用户**。用户是 LDAP 同步来的，改了会被下一次同步覆盖；删了下次同步又回来，且期间该用户登录状态错乱。
2. **不要改 `corp` realm 的 `Frontend URL` 而不改 client 的回调**。改了 base URL 后所有 client 的 redirect 全部失配，表现为「全站 SSO 同时挂」。
3. **不要用 `master` realm 给业务应用建 client**。`master` 是管理域，混用后权限边界消失，且导出备份时容易漏。

## 6. 我卡住了去哪查

| 症状 | 命令 / 位置 | 原因 |
|---|---|---|
| 管理台 502 | `kubectl -n keycloak get pod` | Keycloak 起不来，多半是 PG 没连上 |
| 登录页能出，提交后 500 | `kubectl -n keycloak logs deploy/keycloak --tail=100` | LDAP 连不上或 DB 锁 |
| 所有系统 SSO 同时失效 | 看 `https://keycloak.corp.local/realms/corp` 是否 200 | Keycloak 挂了 |
| 只有 Jenkins 登不上 | Jenkins 的 client secret / redirect | 改 client 配置 |
| 用户明明在 LDAP 里，Keycloak 搜不到 | `User Federation` → `ldap` → `Sync all users` | 同步没跑或 LDAP 搜索 base 不对 |
| 登录后立刻被踢 | `date` 检查服务器时间 | JWT 时间窗校验失败，配 NTP |

设计细节（realm 结构、组映射规则）见 [`08-design/统一身份SSO-Keycloak.md`](../08-design/统一身份SSO-Keycloak.md)。
