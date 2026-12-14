---
title: ArgoCD 运维手册
service: argocd
type: ops
env: [dev, test, prod]
version: v3.6.6
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/argocd/
---

# ArgoCD 运维手册

> GitOps 的"执行者"：仓库里变了 → 它把集群拉齐。当前管 2 个 Application（`maven-helm-dev` / `maven-helm-test`），状态 `Synced + Healthy`。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| ArgoCD 本体、Application/ApplicationSet、同步策略 | Helm chart 内容（`helm/maven-demo`） |
| `ignoreDifferences`、`syncPolicy` | 业务镜像（Harbor） |
| repo-server 的仓库凭据 | Jenkins 侧的构建 |
| 手动 sync / 回滚到某个 commit | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n argocd get pod` | server/repo-server/application-controller/redis/zh-proxy 全 1/1 | controller 挂 = 不再自动同步 |
| 2 | 应用状态 | `kubectl -n argocd get application` | 全部 `Synced` `Healthy` | `OutOfSync` 见 §4 |
| 3 | 页面 | `curl -sk -o /dev/null -w '%{http_code}' https://argocd.corp.local/` | 200 | 502 = server 挂了 |
| 4 | 仓库连通 | 管理台 → Settings → Repositories → 状态 | `Successful` | 红色 = GitLab 凭据或网络 |
| 5 | 同步历史 | 应用页 → History | 最近一次同步是预期版本 | 意外同步看 commit |
| 6 | Redis | `kubectl -n argocd logs deploy/argocd-redis --tail=30` | 无 `OOM` | 缓存丢了会重建，不影响正确性 |

## 3. 组件职责

| 组件 | 作用 | 挂了什么症状 |
| --- | --- | --- |
| `argocd-server` | API / UI | 页面打不开 |
| `argocd-repo-server` | 拉仓库、渲染 Helm/Kustomize | 同步报 `rpc error` |
| `application-controller` | 比对期望与实际、执行同步 | 状态不再刷新、自动同步停 |
| `argocd-redis` | 缓存 | 性能下降，功能不受影响 |
| `argocd-zh-proxy` | 汉化代理 | 页面中文丢失 |

## 4. 最常见的 `OutOfSync` 及处理

| 原因 | 症状 | 处理 |
| --- | --- | --- |
| **HPA 改了副本数** | `spec.replicas` 与 git 不一致，反复 OutOfSync | 配 `ignoreDifferences`（见下） |
| 手动 `kubectl edit` 过资源 | 任意字段漂移 | 用 `kubectl diff` 看差异，决定是同步还是回滚人手改动 |
| Helm 渲染结果不稳定 | 每次 refresh 都变 | 固定 chart 版本与 values |
| 镜像 tag 被覆盖 | `image` 字段不一致 | 改用不可变 tag（tag + commit hash） |

`ignoreDifferences` 的正确写法（针对 HPA 管副本数的场景）：

```yaml
spec:
  ignoreDifferences:
    - group: apps
      kind: Deployment
      jsonPointers:
        - /spec/replicas
  syncPolicy:
    automated:
      selfHeal: true
    syncOptions:
      - RespectIgnoreDifferences=true
```

> 关键是 `RespectIgnoreDifferences=true`。只写 `ignoreDifferences` 不写这条，`selfHeal` 仍会把副本数改回去，和 HPA 打架。

## 5. 手工操作

```bash
# 看差异（不改动）
argocd app diff maven-helm-dev

# 强制刷新（重新拉仓库，解决"仓库明明改了但它没看到"）
argocd app get maven-helm-dev --refresh

# 硬刷新（清缓存后重拉）
argocd app get maven-helm-dev --hard-refresh

# 手动同步
argocd app sync maven-helm-dev

# 回滚到某个历史版本
argocd app history maven-helm-dev
argocd app rollback maven-helm-dev <ID>
```

没装 CLI 时用 UI：应用页 → `REFRESH` / `SYNC` / `HISTORY AND ROLLBACK`。

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| server | `kubectl -n argocd logs deploy/argocd-server --tail=100` |
| controller | `kubectl -n argocd logs statefulset/argocd-application-controller --tail=100` |
| repo-server | `kubectl -n argocd logs deploy/argocd-repo-server --tail=100` |
| 指标 | Prometheus 抓 `argocd_*`；看板「GitOps 与发布」 |

## 7. 容量与水位

| 项 | 当前 | 说明 |
| --- | --- | --- |
| Application | 2 | 规模小 |
| 同步间隔 | 默认 3 分钟轮询 | 单节点够用 |
| 内存 | controller + server 各数百 MiB | 随 Application 数增长 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 3 项 |
| 每周 | 看 OutOfSync 有没有反复出现的应用（说明忽略字段没配全） |
| 每月 | 备份 Application 定义（`kubectl get app -o yaml`）；备份 repo 凭据 |
| 每季 | 升级（见 `04-升级/`）；复核 RBAC 与项目隔离 |

## 9. 变更与回退

- 改 Application：改 `manifests/argocd/` → apply
- 回退：见 `05-回退/ArgoCD-回退.md`；应用级回退用 `argocd app rollback`
- **注意**：ApplicationSet 里的 `path: deploy/overlays/{{.env}}` 指的是 GitLab 上 `root/cicd-demo.git` 的目录，不是本仓库路径

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 应用一直 OutOfSync | `argocd app diff` | HPA 改副本数 / 有人手改过资源 |
| 同步报 `rpc error` | repo-server 日志 | 拉不到仓库（凭据/网络）或 Helm 渲染失败 |
| 页面 502 | `kubectl -n argocd get pod` | server 或 zh-proxy 挂了 |
| 同步成功但 Pod 没更新 | `kubectl -n <ns> rollout status` | 镜像 tag 没变（用了 latest） |
| 一直 `Progressing` | `kubectl -n <ns> get pod` | 新 Pod 起不来，卡在拉镜像/探针 |