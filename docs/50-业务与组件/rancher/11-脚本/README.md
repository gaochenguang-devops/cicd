# rancher 脚本清单

本目录收录 `rancher` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/rancher/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、helm、curl
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `250-rancher-install.sh` | 安装 | 用 Helm 部署 Rancher Server（bootstrapPassword、TLS、入口） | `.env` 有 `RANCHER_ADMIN_PASS` |
| 2 | `251-rancher-localize.sh` | 安装 | 切中文界面并校验语言包生效 | Rancher 已可登录 |

## 3. 执行示例

```bash
# 部署
bash 250-rancher-install.sh

# 汉化
bash 251-rancher-localize.sh
```

## 4. 注意事项

- bootstrapPassword 从 `.env` 注入（脚本内是 `__RANCHER_ADMIN_PASS__` 占位）。
- Rancher 入口走 gateway，后端是 https 类型 Service，反代时需要 `proxy_ssl_verify off`。
