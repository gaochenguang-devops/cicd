# grafana 脚本清单

本目录收录 `grafana` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/monitoring/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl、jq
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `536-deploy-grafana.sh` | 安装 | 部署 Grafana（数据源、看板、管理员密码、入口） | Prometheus 与 Thanos 已就绪 |
| 2 | `540-verify.sh` | 检查 | 数据源连通性、看板加载、面板查询返回是否非空 | Grafana 已部署 |
| 3 | `721-verify-dashboard.sh` | 检查 | 指定看板逐面板校验数据（含磁盘与 inode 这类容易空的面板） | 已知看板 uid 或名称 |

## 3. 执行示例

```bash
# 部署
bash 536-deploy-grafana.sh

# 校验
bash 540-verify.sh
bash 721-verify-dashboard.sh "Kubernetes 生产总览"
```

## 4. 注意事项

- 两个数据源：`thanos-main`（默认，长期指标）、`es-main`（日志检索）。
- 管理员密码取 `.env` 的 `GRAFANA_ADMIN_PASS`。
