# otel 脚本清单

本目录收录 `otel` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/otel-sidecar/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、python3、curl
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `02-inject-sidecar.py` | 安装 | 给目标工作负载注入 OTel sidecar（改 Deployment，加容器与卷挂载） | 应用清单已备份 |
| 2 | `03-verify-sidecar-path.sh` | 检查 | 验证 sidecar 是否注入、端口是否监听、是否收到 span | 注入完成 |
| 3 | `05-verify-all-and-trace.sh` | 检查 | 全量校验并按 trace id 追踪一条完整链路 | 至少一个服务有流量 |

## 3. 执行示例

```bash
# 注入 sidecar
python3 02-inject-sidecar.py -n <命名空间> -d <Deployment>

# 验证
bash 03-verify-sidecar-path.sh
bash 05-verify-all-and-trace.sh
```

## 4. 注意事项

- 无代码侵入的实现方式：sidecar 用 `OTEL_TRACES_EXPORTER=otlp` 从应用日志或 OTLP 端口接收，应用不改代码。
- 注入前先备份原始 Deployment（`kubectl get deploy -o yaml > backup.yaml`），回退靠 `kubectl apply` 原始清单。
