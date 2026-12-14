# keycloak 脚本清单

本目录收录 `keycloak` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/keycloak/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl、jq
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `405-deploy.sh` | 安装 | 部署 Keycloak 与 Postgres，含 PVC、Service、Ingress 走 gateway | 仓库根 .env 已填 `KEYCLOAK_ADMIN_PASS` |
| 2 | `406-configure-realm.sh` | 安装 | 建 corp realm，配 LDAP 联邦与组映射 | 405 完成，OpenLDAP 可用 |
| 3 | `416-create-clients.sh` | 安装 | 批量建 OIDC client（jenkins、harbor、argocd、sonar）并回写 redirectURI | realm 已存在 |

## 3. 执行示例

```bash
# 完整初始化顺序
bash 405-deploy.sh && bash 406-configure-realm.sh && bash 416-create-clients.sh

# 入口自检
curl -k -I https://keycloak.corp.local/
```

## 4. 注意事项

- LDAP 联邦的 bind 密码来自 `.env` 的 `LDAP_ADMIN_PASS`，不要写进脚本。
- client secret 生成后要同步到各产品的 Secret，否则登录会报 invalid_client。
