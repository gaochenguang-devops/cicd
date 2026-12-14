# prometheus 脚本清单

本目录收录 `prometheus` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/monitoring/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl、promtool（可选）
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `520-deploy.sh` | 安装 | 部署 Prometheus（原生配置，21 个 job）与 RBAC、入口 | 集群 Ready，镜像可拉 |
| 2 | `521-verify.sh` | 检查 | 检查 targets 是否全 UP、规则是否加载、告警是否 evaluable | Prometheus 已启动 |

## 3. 执行示例

```bash
# 部署
bash 520-deploy.sh

# 检查 targets 与规则
bash 521-verify.sh
```

## 4. 注意事项

- Prometheus 只负责采集、告警与短期存储，长期存储交给 Thanos；Grafana 默认数据源是 thanos-main。
- target 掉线（TargetDown）时先看 Service/Endpoints 有没有地址，再看 Pod 是否 Running。
