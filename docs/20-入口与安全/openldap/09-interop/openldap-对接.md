---
title: openldap 对接
service: openldap
type: interop
env: [all]
version: 1.5.0
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/openldap/
---

# openldap 对接

## 1 我在链路里的位置

**L3 身份的数据源。** 人只存在我这儿（`ou=people`），Keycloak 通过联邦把我的人变成 token。

```
运维 ──► phpLDAPadmin（:8090）──► openldap（podman，:389）
                                   │ LDAP bind
                                   ▼
                                keycloak（User Federation）
                                   │
                                   └─► 7 个系统的登录
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 认证 |
|---|---|---|---|
| 上游 | 无（数据自持） | — | — |
| 下游 | keycloak | LDAP 389 | `cn=admin,dc=corp,dc=local` |
| 下游 | phpLDAPadmin | LDAP 389（同机容器） | 同一 admin DN |
| 下游 | （可选）Jenkins / GitLab | LDAP 389 | 同一 admin 或只读账号 |

## 3 对接细节

| 项 | 值 |
|---|---|
| 部署形态 | **podman 容器**（不是 K8s 里的 Deployment，`kubectl` 查不到） |
| 镜像 | `osixia/openldap:1.5.0` |
| 端口 | 389（ldap）/ 636（未启用 TLS） |
| Base DN | `dc=corp,dc=local` |
| 组织结构 | `ou=people`（用户）、`ou=groups`（组） |
| 数据目录 | `/data/openldap`（宿主） |
| admin | `cn=admin,dc=corp,dc=local`，口令 `LDAP_ADMIN_PASS` |

**为什么放在 podman 而不是 K8s**：LDAP 早于集群存在，迁进 K8s 要处理数据卷和启动顺序；当前 podman 单容器足够稳，代价是**不在 K8s 监控/备份体系内**（要单独 `slapcat` 备份）。

## 4 关键配置

```bash
# keycloak 侧（User Federation）要填的四个值
Connection URL: ldap://192.168.200.12:389
Bind DN:        cn=admin,dc=corp,dc=local
Bind Credential: $LDAP_ADMIN_PASS
Users DN:       ou=people,dc=corp,dc=local
```

## 5 自检

```bash
# ① 容器在跑
podman ps --filter name=openldap --format '{{.Names}} {{.Status}}'
# 看到什么算成功：openldap Up ...

# ② admin 能 bind
ldapwhoami -x -H ldap://192.168.200.12:389 -D "cn=admin,dc=corp,dc=local" -w "$LDAP_ADMIN_PASS"
# 看到什么算成功：dn:cn=admin,dc=corp,dc=local

# ③ 用户能列出来
ldapsearch -x -H ldap://192.168.200.12:389 -D "cn=admin,dc=corp,dc=local" -w "$LDAP_ADMIN_PASS" \
  -b "ou=people,dc=corp,dc=local" uid | grep -c '^uid:'
# 看到什么算成功：数字 > 0

# ④ 组能列出来（OpenProject/Harbor 的角色映射靠它）
ldapsearch -x -H ldap://192.168.200.12:389 -D "cn=admin,dc=corp,dc=local" -w "$LDAP_ADMIN_PASS" \
  -b "ou=groups,dc=corp,dc=local" cn | grep '^cn:'
# 看到什么算成功：列出组名

# ⑤ Keycloak 那边真的读到了（最终判据）
# Keycloak Console → User Federation → ldap → Test connection / Test authentication
```

## 6 相关

- [openldap 说明](../01-guide/openldap-说明.md)
- [LDAP 新增用户手册](../06-runbook/LDAP新增用户手册.md)
- [OpenLDAP 目录设计](../08-design/OpenLDAP目录.md)
- [身份与账号对接](../../../70-关联与对接/interop/07-config/身份与账号对接.md)
- [keycloak 对接](../../keycloak/09-interop/keycloak-对接.md)
