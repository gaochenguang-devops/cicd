# nexus 脚本清单

本目录收录 `nexus` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/nexus/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、python3、curl
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `600-deploy-nexus.sh` | 安装 | 部署 Nexus 3（PVC、Service、入口、初始密码导出） | PVC 可分配 |
| 2 | `610-bootstrap-nexus.py` | 安装 | 初始化：改 admin 密码、建 maven 仓库、配 LDAP、建角色与用户 | `INIT_PASS` 已从 Pod 取出，`LDAP_BIND_PASS` 已注入 |

## 3. 执行示例

```bash
# 部署
bash 600-deploy-nexus.sh

# 初始化（先取初始密码）
INIT_PASS=$(kubectl -n nexus exec deploy/nexus -- cat /nexus-data/admin.password)
INIT_PASS=$INIT_PASS LDAP_BIND_PASS="$LDAP_ADMIN_PASS" python3 610-bootstrap-nexus.py
```

## 4. 注意事项

- `admin.password` 在第一次登录后会被删除，脚本重跑前先确认当前状态。
- Maven 私服地址 nexus.corp.local/repository/maven-public/，流水线通过 settings.xml 注入。
