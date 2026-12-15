# istio 脚本清单

本目录收录 `istio` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/istio/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、istioctl、helm
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `800-install-istio.sh` | 安装 | 安装 istiod 与 ingressgateway（istioctl 或 helm） | 集群 Ready，镜像已镜像化 |
| 2 | `801-enable-injection.sh` | 安装 | 给命名空间打注入标签，重启工作负载让 sidecar 生效 | istiod 已运行 |
| 3 | `802-enforce-strict-mtls.sh` | 安装 | 把网格切到 STRICT mTLS | 所有工作负载已注入 sidecar |
| 4 | `804-verify-mesh.sh` | 检查 | 校验：sidecar 覆盖率、mTLS 状态、Kiali 数据、目标规则 | 网格运行中 |
| 5 | `806-check-certs.sh` | 检查 | 列出全网格 sidecar 证书剩余时间，判定轮换是否停滞，并给出下一步命令 | Prometheus 可查 |
| 6 | `807-rebuild-stalled-sidecars.sh` | 修复 | 找出剩余低于阈值的 sidecar 并重建 Pod（默认 6h，支持 `--dry-run`） | 已判定为 SDS 半开 |

## 3. 执行示例

```bash
# 安装
bash 800-install-istio.sh

# 开注入（按命名空间）
bash 801-enable-injection.sh <命名空间>

# 全网格校验
bash 804-verify-mesh.sh

# 证书轮换巡检（每天跑一次，或告警后第一条命令）
bash 806-check-certs.sh

# 发现轮换停滞：先空跑确认，再真删
bash 807-rebuild-stalled-sidecars.sh 6 --dry-run
bash 807-rebuild-stalled-sidecars.sh 6
```

## 4. 注意事项

- 全命名空间注入后，没有 sidecar 的 Pod（如 hostNetwork 的 node-exporter）会抓取失败，比例见 `06-排障/`。
- 切 STRICT 之前必须确认所有工作负载都注入了 sidecar，否则会直接 503。
