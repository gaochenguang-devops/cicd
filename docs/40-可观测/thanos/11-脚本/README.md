# thanos 脚本清单

本目录收录 `thanos` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/monitoring/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl、helm
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `702-thanos-apply.sh` | 安装 | 部署 Thanos（sidecar、query、store、compactor）并配置对象存储 | Prometheus 已运行；S3/MinIO 凭据已注入 |
| 2 | `703-thanos-verify.sh` | 检查 | 校验 query 能看到历史数据、store 已连、compactor 无报错 | 702 完成且已过 10 分钟 |

## 3. 执行示例

```bash
# 部署
bash 702-thanos-apply.sh

# 验证历史数据可查
bash 703-thanos-verify.sh
```

## 4. 注意事项

- `THANOS_S3_PASS` 从 `.env` 注入，脚本里是 `__THANOS_S3_PASS__` 占位。
- Thanos 只存指标，不接日志和链路。
