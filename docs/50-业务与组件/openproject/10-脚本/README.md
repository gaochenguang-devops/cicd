# openproject 脚本清单

本目录收录 `openproject` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/openproject/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、ruby（容器内执行）
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `500-deploy-openproject.sh` | 安装 | 部署 OpenProject（web、worker、cron + Postgres）并输出管理员密码 | PVC 可用 |
| 2 | `550-install-cron.sh` | 安装 | 装定时任务：LDAP 组同步、通知、备份 | OpenProject 已可用 |
| 3 | `sync-groups.sh` | 检查 | 立即执行一次 LDAP 组到项目角色同步，并打印变更 | LDAP 与 OpenProject 均可用 |

## 3. 执行示例

```bash
# 部署
bash 500-deploy-openproject.sh

# 装定时同步
bash 550-install-cron.sh

# 手工同步一次看效果
bash sync-groups.sh
```

## 4. 注意事项

- 管理员密码在部署时随机生成并写到 Secret，取值见 `.env` 的 `OPENPROJECT_ADMIN_PASS`。
- 组到角色的映射在 `ldap-group-roles.json`，改完重跑 sync-groups.sh。
