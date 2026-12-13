---
title: OpenLDAP 使用手册
service: openldap
type: usage
env: [dev, test, prod]
version: 1.5.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: scripts/ldap/
---

# OpenLDAP 使用手册

> 全部操作在 `ssh root@192.168.200.12` 之后执行。它有网页界面，但**命令行更快也更准**，两种都写。

## 1. 开始之前

```bash
podman ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}' | grep -E 'openldap|phpldapadmin'
```

**判据**：两个容器都是 `Up`。如果 `Exited`，先 `podman start openldap phpldapadmin`，等 5 秒再查。

```bash
# 连通性自测（不输密码也能看出服务在不在）
podman exec openldap ldapsearch -x -H ldap://localhost -b "dc=corp,dc=local" -s base 2>&1 | head -5
```

**判据**：看到 `dn: dc=corp,dc=local` 和 `objectClass: top`。

## 2. 第一次上手：加一个人（网页方式，5 分钟）

### 第 1 步：登录管理界面

`https://ldapadmin.corp.local` → `Login`：

| 字段 | 值 |
|---|---|
| Login DN | `cn=admin,dc=corp,dc=local` |
| Password | 见 `.env` 的 `LDAP_ADMIN_PASS` |

**看到什么**：左侧树形目录，根节点 `dc=corp,dc=local`，下面 `ou=people`、`ou=groups`。

### 第 2 步：新建用户

左侧点 `ou=people` → 右侧 `Create a new entry here` → 模板选 **`Generic: User Account`** → 填：

| 字段 | 填什么 | 注意 |
|---|---|---|
| RDN | `uid` | 不要改 |
| uid | `zhangsan` | 登录名，全小写 |
| Common Name | `张三` | 显示名 |
| Last Name | `Zhang` | 必填，不能空 |
| Password | 初始密码 | 至少 8 位 |
| GID Number | `5000` | 与 `ou=groups` 里的编号对应 |

点 `Create Object`。

**成功标志**：`ou=people` 下出现 `uid=zhangsan`，点开能看到 `userPassword` 是 `{SSHA}...`（加密后的，看不到明文是正常的）。

### 第 3 步：把人加进组

左侧 `ou=groups` → 找到组（如 `cn=devops`）→ `Add new attribute` → `member` → 填 `uid=zhangsan,ou=people,dc=corp,dc=local` → `Update Object`。

**成功标志**：组的 `member` 属性里出现这个 DN。

### 第 4 步：让 Keycloak 同步

浏览器打开 `https://keycloak.corp.local/admin/` → realm 选 `corp` → `User Federation` → `ldap` → 点 **`Sync all users`**。

**成功标志**：`Users` 里搜 `zhangsan` 能搜到。

### 第 5 步：验证能登录

新开无痕窗口打开 `https://jenkins.corp.local`，用 `zhangsan` + 刚设的密码登录。

**成功标志**：能进 Jenkins（权限可能只是只读，但登录本身应成功）。

## 3. 日常任务

### 任务 A：重置某人的密码

**网页**：`ou=people` → 点用户 → `userPassword` 行点 `修改` → 输新密码 → `Update Object`。

**命令行**：

```bash
NEWPASS='NewPass@2026'
HASH=$(podman exec openldap slappasswd -s "$NEWPASS")
podman exec openldap ldapmodify -x -H ldap://localhost \
  -D "cn=admin,dc=corp,dc=local" -w "$LDAP_ADMIN_PASS" <<EOF
dn: uid=zhangsan,ou=people,dc=corp,dc=local
changetype: modify
replace: userPassword
userPassword: $HASH
EOF
```

**成功标志**：输出 `modifying entry "uid=zhangsan,..."`，没有 `ldap_modify: ... (49)`（那是旧密码错）。

**改完必须做的事**：让 Keycloak 同步一次（任务 D），否则 Keycloak 缓存里可能还是旧状态。

### 任务 B：停用一个人（离职，不删数据）

推荐做法是**从组里移除 + 设一个不可登录的密码**，不要直接删账号（历史记录会断）。

```bash
# ① 从所有组里移除
podman exec openldap ldapmodify -x -H ldap://localhost -D "cn=admin,dc=corp,dc=local" -w "$LDAP_ADMIN_PASS" <<'EOF'
dn: cn=devops,ou=groups,dc=corp,dc=local
changetype: modify
delete: member
member: uid=zhangsan,ou=people,dc=corp,dc=local
EOF

# ② 密码改成随机值（本人就登不上了）
podman exec openldap ldapmodify -x -H ldap://localhost -D "cn=admin,dc=corp,dc=local" -w "$LDAP_ADMIN_PASS" <<EOF
dn: uid=zhangsan,ou=people,dc=corp,dc=local
changetype: modify
replace: userPassword
userPassword: $(podman exec openldap slappasswd -s "$(head -c16 /dev/urandom | base64)")
EOF
```

顺手踢掉 Keycloak 会话（`Sessions` → 搜人 → Logout），否则他会话还在，最长能撑 30 分钟。

### 任务 C：查一个人（不登录网页）

```bash
podman exec openldap ldapsearch -x -H ldap://localhost \
  -D "cn=admin,dc=corp,dc=local" -w "$LDAP_ADMIN_PASS" \
  -b "ou=people,dc=corp,dc=local" "(uid=zhangsan)" uid cn mail memberOf
```

**看到什么**：一条记录，含 `uid`、`cn`、`mail`。如果 `memberOf` 是空的，说明没进任何组。

### 任务 D：手动触发 Keycloak 同步

**没有命令行一键同步的官方 API**（26.x 需要 admin token 调 `POST /admin/realms/corp/user-storage/<id>/sync`）。最简单是网页点，或者：

```bash
TOKEN=$(curl -sk -d 'client_id=admin-cli' -d 'username=admin' \
  -d "password=$KEYCLOAK_ADMIN_PASS" -d 'grant_type=password' \
  https://keycloak.corp.local/realms/master/protocol/openid-connect/token | jq -r .access_token)
SID=$(curl -sk -H "Authorization: Bearer $TOKEN" \
  https://keycloak.corp.local/admin/realms/corp/components?type=org.keycloak.storage.UserStorageProvider | jq -r '.[0].id')
curl -sk -X POST -H "Authorization: Bearer $TOKEN" \
  "https://keycloak.corp.local/admin/realms/corp/user-storage/$SID/sync?action=triggerFullSync"
```

**成功标志**：返回 200，Keycloak 日志出现 `Sync completed`。

### 任务 E：备份 / 恢复目录

```bash
# 备份（导出为 ldif）
podman exec openldap slapcat -l /tmp/ldap-backup.ldif
podman cp openldap:/tmp/ldap-backup.ldif /backup/ldap-$(date +%F).ldif
ls -lh /backup/ldap-*.ldif

# 恢复（先停容器，清空数据卷，再导入）
podman stop openldap
mv /data/openldap /data/openldap.bak-$(date +%F)
mkdir -p /data/openldap
podman start openldap && sleep 5
podman cp /backup/ldap-<日期>.ldif openldap:/tmp/r.ldif
podman exec openldap slapadd -l /tmp/r.ldif
podman restart openldap
```

**成功标志**：`ldapsearch` 能查回备份时的人数和组数。

### 任务 F：容器挂了怎么拉起来

```bash
podman ps -a | grep openldap
podman logs --tail=50 openldap
podman start openldap
podman logs -f openldap        # 看是否出现 "slapd starting"
```

**如果容器被删了**（比如误跑 `podman system prune`）：数据和配置在 `/data/openldap` 还在，用原镜像重建即可，但要保证 `--volume /data/openldap:/var/lib/ldap` 挂对，否则会得到一套空目录。

## 4. 权限与角色

| 身份 | 权限 |
|---|---|
| `cn=admin,dc=corp,dc=local` | 读写全部 |
| 通过 Keycloak 登录的业务用户 | 只读自己，不能改目录 |
| 匿名（`-x` 不带 `-D`） | 能读部分（取决于 ACL），不加 `-D` 查不到密码字段 |

**没有分级管理员**：一个 admin DN 管全部，谁拿到密码谁就能改所有人。

## 5. 三条红线

1. **不要在 Keycloak 里「删用户」或「改密码」**。它是只读镜像，改了会被同步覆盖，且可能造成「Keycloak 显示正常但实际登不上」的错乱。
2. **不要 `podman system prune -a`**。这个命令会删掉停止的容器和未使用镜像，`openldap` 一旦被删，虽然数据卷还在，但重建时如果忘了挂 `/data/openldap`，就会起一套空目录，所有人登不上。
3. **不要直接改 `/data/openldap` 里的 `.mdb` 文件**。LDAP 的 BDB/MDB 后端有锁文件，手工改会损坏数据库。要改就走 `ldapmodify`，要备份就走 `slapcat`。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| 容器起不来 | `podman logs openldap` | 数据目录权限（需 uid 1001）/ 上次异常退出有锁文件 |
| 所有人 SSO 登不上 | `podman ps` + Keycloak 日志的 LDAP 报错 | openldap 挂了 |
| 新加的人 Keycloak 搜不到 | `ldapsearch` 确认人在 + 手动 Sync | 同步没跑 |
| 登录报「密码错误」但密码是对的 | 检查 `userPassword` 是否 `{SSHA}` 而非明文 | 用 `slappasswd` 生成哈希 |
| phpLDAPadmin 打不开 | `curl -I http://127.0.0.1:8080` | 容器挂了，或 gateway 的 ldapadmin 站点配错 |
| Keycloak 报 `LDAP error 49` | 检查 Keycloak 里配的 bind DN 密码 | 绑定账号密码错 |

目录结构设计（为什么只有两个 OU、组怎么命名）见 [`08-design/OpenLDAP目录.md`](../08-design/OpenLDAP目录.md)。
