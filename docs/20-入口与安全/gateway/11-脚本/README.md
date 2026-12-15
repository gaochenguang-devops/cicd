# gateway 脚本清单

本目录收录 `gateway` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/gateway/`，本目录是快照：改脚本请改源目录，再同步回本目录。

> 2026-12-15 入口已迁到 Gateway API。**现行入口只认 550/551/552**；421/422/423 属于旧 nginx 方案，仅在回滚后使用。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py --script <本地脚本> --timeout 300`

## 2. 现行脚本（Gateway API）

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `550-apply-gateway-api.sh` | 安装 | 幂等安装/更新入口：CRD → Gateway → auth-proxy → 19 条 HTTPRoute，并等 Programmed | 已装 istiod；`gateway-tls` / `gateway-basic-auth` 两个 Secret 存在 |
| 2 | `551-verify-gateway-api.sh` | 检查 | 19 站点 ×（无凭据/带凭据）+ 80 跳转 + 路由状态 + 与仓库清单 `kubectl diff` | 入口已切换完成 |
| 3 | `552-rollback-gateway-api.sh` | 回退 | Gateway 让出 210 → 旧 nginx svc 改回 210 → 起 2 副本，验证 `server: nginx` | 旧 nginx 资源未被删除 |

## 3. 旧方案脚本（回滚后使用）

| # | 脚本 | 类型 | 作用 |
|---|---|---|---|
| 4 | `421-gateway-deploy.sh` | 安装 | 部署或重载 nginx gateway：生成 ConfigMap（vhost 与后端 ClusterIP）后滚动重启 |
| 5 | `422-verify-routes.sh` | 检查 | 逐个域名打 443，输出 HTTP 状态码对照表 |
| 6 | `423-diagnose.sh` | 检查 | 四层诊断入口异常：Pod、Service、Endpoints、ConfigMap 语法、后端连通 |
| 7 | `447-verify-no-nodeport.sh` | 检查 | 确认全集群没有 NodePort Service（架构要求全 ClusterIP） |

## 4. 执行示例

```bash
# 现行：部署/更新入口并回归
bash 550-apply-gateway-api.sh
GATEWAY_BASIC_PASS=__GATEWAY_BASIC_PASS__ bash 551-verify-gateway-api.sh

# 回退到 nginx
bash 552-rollback-gateway-api.sh
```

## 5. 注意事项

- `550` 是幂等的，重复执行不会重建资源；CRD 已存在时自动跳过（588 KB 的 CRD 不必每次 apply）。
- `551` 的 `kubectl diff` 需要 `manifests/gateway-api/` 在可访问路径；不在仓库根时用 `GWAPI_DIR=` 指定。
- 切流量前必须确认 19 站点四组比对一致；`551` 内置判据，异常项会以 `★` 标出并返回非 0。
- 回滚依赖 `gateway/gateway-tls`、`gateway/gateway-basic-auth` 两个 Secret，**任何时候都不要删**。
- 后端地址只写 Service 名 + 端口，不要再写 NodePort 或 Pod IP。
