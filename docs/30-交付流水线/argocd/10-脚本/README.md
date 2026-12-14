# argocd 脚本清单

本目录收录 `argocd` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/argocd/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、helm、argocd CLI（可选）
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `05-argocd.sh` | 安装 | 首次部署 ArgoCD（命名空间、清单、Service、入口域名） | 集群 Ready，镜像可从 Harbor 拉取 |
| 2 | `240-argocd-helm-deploy.sh` | 安装/升级 | 用 Helm 部署或升级 ArgoCD，并把 GitLab 凭据写进 Secret | `.env` 有 `GITLAB_PAT` |
| 3 | `101-argo-health.sh` | 检查 | 健康检查：Pod、Application 同步状态、repo 连通性 | ArgoCD 已部署 |

## 3. 执行示例

```bash
# 首次安装
bash 05-argocd.sh

# 升级到新版本并保留配置
bash 240-argocd-helm-deploy.sh

# 健康检查
bash 101-argo-health.sh
```

## 4. 注意事项

- Application 的 `syncPolicy` 已开启 `RespectIgnoreDifferences`，HPA 改副本数不会被回滚，原因见 `07-配置/`。
- 管理台 argocd.corp.local 走 gateway，SSO 由 keycloak 提供。
