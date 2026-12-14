# design 脚本清单

本目录收录 `design` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/observability/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12 或本地（脚本用 python3 打 HTTP API）
- 依赖工具：python3、requests、curl
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `72-audit-dashboards.py` | 检查 | 全量审计 Grafana 看板：数据源引用、面板查询、空数据面板清单 | Grafana 可访问，API token 已配置 |
| 2 | `91-final-acceptance.py` | 检查 | 可观测性总验收：指标、日志、链路三条链是否都有数据 | 三套栈都已部署 |

## 3. 执行示例

```bash
# 先审计看板（找出空面板）
python3 72-audit-dashboards.py

# 全链路验收
python3 91-final-acceptance.py
```

## 4. 注意事项

- `design` 是可观测总览这个虚拟产品的目录名，实际采集与存储在 prometheus / thanos / grafana / elk / jaeger 各产品下。
- 审计脚本只读 Grafana API，不会改看板；需要改看板时用 `07-配置/` 里的看板源文件。
