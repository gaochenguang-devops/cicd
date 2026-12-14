# elk 脚本清单

本目录收录 `elk` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/elk/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl、jq
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `905-deploy.sh` | 安装 | 部署 ES、Kibana、Logstash、Filebeat（DS），含 PVC 与入口 | 节点 vm.max_map_count 已调，镜像已镜像化 |
| 2 | `911-demo-traffic.sh` | 安装/验证 | 造业务日志，验证「采集→传输→入库→检索」四段是否通 | ELK 已部署 |
| 3 | `912-verify-query-semantics.sh` | 检查 | 用固定查询验证索引模板、字段映射与检索语义（k8s-logs-*） | 已有至少一条日志入库 |

## 3. 执行示例

```bash
# 部署
bash 905-deploy.sh

# 造日志并验证
bash 911-demo-traffic.sh
bash 912-verify-query-semantics.sh
```

## 4. 注意事项

- Filebeat 采集 `/var/log/containers/*.log`，用 `host: ${NODE_NAME}` 标记来源，经 Logstash 5044 进 ES 的 `k8s-logs-*`。
- ES 密码取 `.env` 的 `ELASTIC_PASSWORD`；Kibana 入口有 Basic 认证保护。
