# openldap 脚本清单

本目录收录 `openldap` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/ldap/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、ldapsearch
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `121-ldap-install.sh` | 安装 | 部署 OpenLDAP（osixia 镜像）并建 dc=corp,dc=local 基础结构 | PVC 可用，`LDAP_ADMIN_PASS` 已配置 |
| 2 | `120-probe-ldap.sh` | 检查 | 匿名与管理员两种 bind，验证 baseDN 与条目数 | 121 已完成 |
| 3 | `188-regress.sh` | 检查 | 回归：用户与组条目数、posixAccount 属性、各接入方 bind 是否全绿 | 日常巡检或改动目录结构后 |

## 3. 执行示例

```bash
# 安装
bash 121-ldap-install.sh

# 检查（推荐日常跑这个）
bash 120-probe-ldap.sh
bash 188-regress.sh
```

## 4. 注意事项

- `.env` 里的 `LDAP_ADMIN_PASS` 是唯一真源，改密码后要同步 Keycloak、GitLab、Jenkins、Harbor 的联邦配置。
- phpLDAPadmin 入口 ldapadmin.corp.local，由 gateway 反代到宿主机 8090。
