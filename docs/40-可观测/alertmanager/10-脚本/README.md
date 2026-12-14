# alertmanager 脚本清单

本目录收录 `alertmanager` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/monitoring/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、promtool（可选）、curl
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `601-apply-alerting.sh` | 安装 | 下发 Alertmanager 配置与 Prometheus 告警规则（ConfigMap 方式，热加载） | Prometheus 与 Alertmanager 已部署 |
| 2 | `616-rule-check.sh` | 检查 | 规则语法校验（promtool）+ 检查是否存在指向已下线服务的规则 | 有 promtool 或 Prometheus Pod |
| 3 | `605-alert-health.sh` | 检查 | 告警链路健康：firing 数量、静默、抑制、通知通道可达 | Alertmanager 运行中 |

## 3. 执行示例

```bash
# 改规则后热加载
bash 601-apply-alerting.sh

# 校验规则 + 找失效规则（podinfo/webapp 这类已删服务的规则）
bash 616-rule-check.sh

# 看当前告警
bash 605-alert-health.sh
```

## 4. 注意事项

- 已下线服务（podinfo、webapp 等）的规则要从 ConfigMap 里删掉，否则会一直 firing。
- 基本认证保护由 gateway 做，账号 monitoring，密码取 `.env` 的 `GATEWAY_BASIC_PASS`。
