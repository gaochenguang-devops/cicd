# 跨产品联调 脚本清单

本目录收录 `跨产品联调` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/verify/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12 或任意能访问 corp.local 的机器
- 依赖工具：bash、kubectl、curl、jq
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `900-e2e-three.sh` | 检查 | 三条链路（指标、日志、链路）联合验收，一次跑完给结论 | 所有产品已部署 |
| 2 | `960-final-access-monitoring.sh` | 检查 | 入口与监控终检：20 个域名状态码 + 关键 target 是否 UP | gateway 与监控栈运行中 |

## 3. 执行示例

```bash
# 三条链路联合验收
bash 900-e2e-three.sh

# 入口 + 监控终检
bash 960-final-access-monitoring.sh
```

## 4. 注意事项

- 两个脚本都是只读验收，不改任何资源，可以随时跑。
- 结论分三段：指标（Prometheus/Thanos）、日志（ELK）、链路（OTel/Jaeger），任一段 FAIL 即说明该栈需回到对应产品排查。
