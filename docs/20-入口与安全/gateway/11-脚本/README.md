# gateway 脚本清单

本目录收录 `gateway` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/gateway/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、helm、curl
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `421-gateway-deploy.sh` | 安装 | 部署或重载 gateway：生成 ConfigMap（vhost 与后端 ClusterIP）后滚动重启 | TLS Secret 已存在，后端 Service 已就绪 |
| 2 | `422-verify-routes.sh` | 检查 | 逐个域名打 443，输出 HTTP 状态码对照表 | gateway Pod Running |
| 3 | `423-diagnose.sh` | 检查 | 四层诊断入口异常：Pod、Service、Endpoints、ConfigMap 语法、后端连通 | 出现 502/504 或证书错误时 |
| 4 | `447-verify-no-nodeport.sh` | 检查 | 确认全集群没有 NodePort Service（架构要求全 ClusterIP） | 任何变更之后 |

## 3. 执行示例

```bash
# 改完 vhost 后热生效（不断流）
bash 421-gateway-deploy.sh          # nginx -t 通过才滚动重启

# 验证
bash 422-verify-routes.sh
bash 447-verify-no-nodeport.sh
```

## 4. 注意事项

- 切流量前必须 `nginx -t` 通过；脚本内置校验，失败即中止，不会把坏配置推上去。
- 后端地址只写 ClusterIP 加端口，不要再写 NodePort 或 Pod IP。
