---
title: OpenLDAP 运维手册
service: openldap
type: ops
env: [dev, test, prod]
version: osixia/openldap 1.5.0
status: active
owner: Morning
updated: 2026-12-14
paths: scripts/ldap/
---

# OpenLDAP 运维手册

> 全站账号的**唯一真源**：12 个人员条目（10 个 `uid=` + 2 个 `cn=`）、5 个组。Keycloak 通过联邦只读同步，GitLab 通过 LDAP 同步组。它跑在 **podman 容器**里，不在 K8s 里——这是最容易搞错的一点。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| 目录树结构（`dc=corp,dc=local`）、人员、组 | 登录页与 token（`keycloak/`） |
| phpLDAPadmin（宿主 `:8090`） | 各系统的授权 |
| LDIF 导出备份 | 用户密码策略（Keycloak 侧） |
| 组成员关系 | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 容器状态 | `podman ps --format '{{.Names}}\t{{.Status}}'` | `openldap` Up、`phpldapadmin` Up | 挂了 `podman start openldap` |
| 2 | 端口监听 | `ss -lntp \| grep -E '389\|636\|8090'` | 389、8090 有监听 | 无监听 = 容器没起或端口冲突 |
| 3 | 匿名根查询 | `ldapsearch -x -H ldap://127.0.0.1:389 -b 'dc=corp,dc=local' -s base dn` | 返回 `dn: dc=corp,dc=local` | 超时 = 服务挂了 |
| 4 | 认证 bind | `ldapwhoami -x -H ldap://127.0.0.1:389 -D 'cn=admin,dc=corp,dc=local' -w "$LDAP_ADMIN_PASSWORD"` | `dn:cn=admin,...` | 口令来自 `.env`，别硬编码 |
| 5 | 人员数量 | `ldapsearch -x -H ldap://127.0.0.1:389 -b 'ou=people,dc=corp,dc=local' dn \| grep -c '^dn:'` | 12 左右 | 掉 0 = 挂载卷丢了 |
| 6 | 数据目录 | `du -sh /data/openldap` | 稳定在几十 MB | 突增看日志 |

## 3. 目录结构（改之前先认清）

```
dc=corp,dc=local
├── cn=admin                 # 管理账号
├── ou=people                # 人员：uid=xxx 或 cn=xxx
└── ou=groups                # 组：cn=平台组/开发组/…
```

**已知脏数据（属于技术债）**：

- 有一个 `cn=test` 组建在 Base 下，**不在 `ou=groups`**，经 Keycloak 会带出非预期组
- `cn=gao fei` 的 DN 含空格，某些客户端会解析失败
- 有一个中文名条目编码异常

清理前要确认没有系统依赖它，步骤见 `08-设计/OpenLDAP目录.md` §2.3。

## 4. 常用操作

```bash
# 查一个人
ldapsearch -x -H ldap://127.0.0.1:389 -b 'ou=people,dc=corp,dc=local' '(uid=dev01)'

# 查一个组的成员
ldapsearch -x -H ldap://127.0.0.1:389 -b 'ou=groups,dc=corp,dc=local' '(cn=平台组)' member

# 加人（LDIF 方式，最稳）
cat > /tmp/add-user.ldif <<'EOF'
dn: uid=zhangsan,ou=people,dc=corp,dc=local
objectClass: inetOrgPerson
objectClass: posixAccount
uid: zhangsan
cn: 张三
sn: 张三
mail: zhangsan@corp.local
uidNumber: 1010
gidNumber: 1010
homeDirectory: /home/zhangsan
userPassword: ChangeMe_123
EOF
ldapadd -x -H ldap://127.0.0.1:389 -D 'cn=admin,dc=corp,dc=local' -w "$LDAP_ADMIN_PASSWORD" -f /tmp/add-user.ldif

# 加进组
ldapmodify -x -H ldap://127.0.0.1:389 -D 'cn=admin,dc=corp,dc=local' -w "$LDAP_ADMIN_PASSWORD" <<'EOF'
dn: cn=平台组,ou=groups,dc=corp,dc=local
changetype: modify
add: member
member: uid=zhangsan,ou=people,dc=corp,dc=local
EOF

# 改密码
ldappasswd -x -H ldap://127.0.0.1:389 -D 'cn=admin,dc=corp,dc=local' -w "$LDAP_ADMIN_PASSWORD" \
  -s 'NewPass_456' 'uid=zhangsan,ou=people,dc=corp,dc=local'
```

加完人必须做两件事，否则用户登不上：

1. Keycloak 管理台 → User federation → `ldap` → **Sync all users**
2. GitLab 侧等 `ldap-gitlab-sync.timer` 跑一轮（或手工触发）

## 5. 备份与恢复

```bash
# 全量导出（含数据，不含用户密码哈希时加 -LLL；要密码哈希就别加 -x 的匿名）
slapcat -v -l /data/backups/ldap-$(date +%F).ldif
# 或远程方式
ldapsearch -x -H ldap://127.0.0.1:389 -D 'cn=admin,dc=corp,dc=local' -w "$LDAP_ADMIN_PASSWORD" \
  -b 'dc=corp,dc=local' > /data/backups/ldap-$(date +%F).ldif
```

恢复用 `slapadd`（停服务后导入，再起）。**恢复前先把当前数据目录整个 `cp -a` 备份一份**。

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 容器日志 | `podman logs openldap --tail=100` |
| 操作日志 | `podman logs openldap \| grep -i 'conn=\|op='`（需要开 `loglevel`） |
| phpLDAPadmin | 浏览器 `http://<宿主>:8090` |
| 指标 | 无原生 exporter，靠 blackbox 探 389 端口存活 |

## 7. 容量与水位

| 项 | 当前 | 说明 |
| --- | --- | --- |
| 人员 | 12 | 规模极小 |
| 组 | 5 | — |
| 数据目录 | 几十 MB | 不构成容量压力 |
| 端口 | 389（明文）/ 636（LDAPS，视配置） | 集群内部走 389 明文，见已知缺口 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 3 项 |
| 每周 | `ldapsearch` 导出一次 ldif 备份；核对人数与 Keycloak 一致 |
| 每月 | 清理离职账号（先从组里移，再删条目） |
| 每季 | 复核组与权限映射；处理 §3 的脏数据 |

## 9. 变更与回退

- 改目录结构前必须 `slapcat` 全量导出
- 回退：`podman stop openldap` → 用备份 ldif 重建数据目录 → `podman start`
- 详见 `05-回退/`

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 所有系统登录失败 | `podman ps \| grep openldap` | 容器挂了（宿主重启后没设自动启动） |
| Keycloak 联邦报红 | 管理台 Test connection | bind DN/口令错，或 389 不通 |
| 新加的人登不上 | `ldapsearch '(uid=xxx)'` | 忘了 Sync users 或没加进组 |
| 登录后没权限 | 看组 `member` 属性 | 组成员没加，或各系统映射规则没覆盖 |
| phpLDAPadmin 打不开 | `ss -lntp \| grep 8090` | 容器挂了 / 网关 `ldapadmin-host` 后端不对 |