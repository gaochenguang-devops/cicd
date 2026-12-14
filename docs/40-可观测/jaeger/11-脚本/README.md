# jaeger 脚本清单

本目录收录 `jaeger` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/tracing/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl、helm
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `631-jaeger-install.sh` | 安装 | 部署 Jaeger（all-in-one 或 collector+query）与存储 | OTel Collector 已能把 span 送出来 |
| 2 | `633-jaeger-domain.sh` | 安装 | 把 jaeger 域名接入 gateway（vhost + 后端 ClusterIP） | Jaeger Service 已就绪 |
| 3 | `634-wire-otel-traces.sh` | 安装 | 把 OTel Collector 的 traces exporter 指向 Jaeger 并验证有 span | 631/633 完成 |

## 3. 执行示例

```bash
# 安装 + 接入口 + 接链路
bash 631-jaeger-install.sh && bash 633-jaeger-domain.sh && bash 634-wire-otel-traces.sh

# 验证有 span
curl -k -s "https://jaeger.corp.local/api/services" | head -c 300
```

## 4. 注意事项

- jaeger 只做链路追踪，不再承担指标与日志；指标走 Prometheus/Thanos，日志走 ELK。
- 报 `ERR_INVALID_RESPONSE` 时先查 gateway 到后端 ClusterIP 的连通与协议（http 而非 https 后端）。
