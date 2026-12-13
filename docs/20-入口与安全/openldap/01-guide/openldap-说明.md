---
title: OpenLDAP 是什么
service: openldap
type: guide
env: [dev, test, prod]
version: 1.5.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: scripts/ldap/
---

# OpenLDAP 是什么

## 1. 一句话

**全公司唯一的账号目录**：谁有哪些账号、属于哪个组，都记在它里面。Keycloak 从它读用户，其他系统通过 Keycloak 间接用它。

它**不在 K8s 里**，是宿主机上的两个 podman 容器：`openldap`（目录服务，`1.5.0`）+ `phpldapadmin`（网页管理界面，`0.9.0`）。这是早期迁移留下的形态，至今仍在服役。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 一份用户清单，多系统共用 | 单点登录（那是 Keycloak 的事） |
| 分组管理（开发/运维/测试） | 应用内权限（组名只是标签，怎么解释看应用） |
| 统一改密码，一处生效 | 密码强度策略、MFA（当前未配） |
| 网页界面加人（不用记 ldif 语法） | 高可用（单容器，挂了所有 SSO 都登不上） |

## 3. 在你这套环境里长什么样

```
宿主机 192.168.200.12
  ├── podman: openldap:1.5.0        监听 389，数据卷 /data/openldap
  └── podman: phpldapadmin:0.9.0    监听 8080 → gateway 反代 ldapadmin.corp.local
          │
          ▼
      Keycloak（LDAP 联邦，只读同步）
          │
          ▼
      Jenkins / ArgoCD / Harbor / GitLab
```

| 项 | 值 |
|---|---|
| Base DN | `dc=corp,dc=local` |
| 用户 OU | `ou=people,dc=corp,dc=local` |
| 组 OU | `ou=groups,dc=corp,dc=local` |
| 管理员 DN | `cn=admin,dc=corp,dc=local` |
| 端口 | `389`（明文，仅集群内网） |
| 管理界面 | `https://ldapadmin.corp.local` |
| 数据目录 | `/data/openldap`（宿主机） |

## 4. 必须知道的 4 个概念

**DN（Distinguished Name）**：一个对象的完整路径，从最具体写到最顶层。`uid=zhangsan,ou=people,dc=corp,dc=local` 读作「corp.local 域下 people 组织里的 zhangsan」。

**OU（Organizational Unit）**：目录里的「文件夹」，用来分类。本环境只有两个：`people`（人）和 `groups`（组）。

**objectClass**：决定这个条目能有哪些属性。用户用 `inetOrgPerson`，组用 `groupOfNames` 或 `posixGroup`。

**只读同步**：Keycloak 那侧看到的用户是「镜像」，改不了。**所有写操作都必须回到 LDAP**，这是新手最常踩的坑。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Keycloak | 唯一消费方（联邦），它挂了 → 所有 SSO 登录失败 |
| phpLDAPadmin | 管理界面，改了配置要重启容器 |
| gateway | `ldapadmin.corp.local` 的入口 |
| 宿主机 podman | 容器运行时；**`podman system prune` 会把它删掉** |
| backup | 数据在 `/data/openldap`，必须一起备份 |

## 6. 从哪进去

| 用途 | 地址 / 命令 |
|---|---|
| 网页管理（加人、改组） | `https://ldapadmin.corp.local`，登录 DN `cn=admin,dc=corp,dc=local` |
| 命令行查询 | `podman exec openldap ldapsearch -x -H ldap://localhost -D "cn=admin,dc=corp,dc=local" -w '<密码>' -b "dc=corp,dc=local"` |
| 容器状态 | `podman ps -a \| grep -E 'openldap\|phpldapadmin'` |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 所有系统登不上 | `podman ps` 看 openldap 是否 Up；再看 Keycloak 日志的 LDAP 报错 |
| 管理页面打不开 | phpldapadmin 容器挂了，或 gateway 的 `ldapadmin` 站点配错 |
| 加的人登录不了 | 密码没设 / `userPassword` 字段空 / 账号被 disable |
| Keycloak 同步不到新用户 | Keycloak 里手动 `Sync all users` |
| 容器重启后数据没了 | 数据卷没挂，写了容器内临时目录 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么加人、改组、重置密码 | [`03-usage/openldap-使用手册.md`](../03-usage/openldap-使用手册.md) |
| 目录结构为什么这么设计 | [`08-design/OpenLDAP目录.md`](../08-design/OpenLDAP目录.md) |
| 加完人怎么让他能登 Jenkins | [`../../20-入口与安全/keycloak/03-usage/keycloak-使用手册.md`](../../../20-入口与安全/keycloak/03-usage/keycloak-使用手册.md) |
