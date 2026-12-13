---
title: argocd 对接
service: argocd
type: interop
env: [all]
version: 3.6.6
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/argocd/
---

# argocd 对接

## 1 我在链路里的位置

**L4 的「部署执行者」。** 我不构建，只把 git 里的清单同步到集群。

```
git（gitops 仓库）──poll/webhook──► ArgoCD ──apply──► kube-apiserver
                                      │
                                      ├── OIDC 登录 → keycloak
                                      └── 指标 → prometheus（8082/8083/9001）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 认证 | 断了会怎样 |
|---|---|---|---|---|
| 上游 | GitLab | HTTPS 443 git | `GITLAB_PAT` / deploy key | `repo not accessible`，同步失败 |
| 上游 | kube-apiserver | 443 | SA `argocd-application-controller` | 所有 App `Unknown` |
| 上游 | keycloak | HTTPS | client `argocd` | 只能本地 admin 登录 |
| 下游 | 业务 ns | apply/delete | — | 部署不落地 |
| 被监控 | prometheus | 8082 / 8083 / 9001 | — | 三个 job DOWN |

## 3 当前托管的 Application（实测）

| App | 目标 ns | 状态 |
|---|---|---|
| `maven-helm-dev` | `maven-gitops-dev` | Synced |
| `maven-helm-test` | `maven-gitops-test` | Synced |

生产（`maven-gitops-prod`）走 Jenkins 审批后手动/直推，避免 ArgoCD 自动同步绕过审批。

## 4 与 HPA 的冲突（必须配 ignoreDifferences）

ArgoCD 认为「git 是唯一真相」，但 HPA 会实时改 `replicas`，两边打架 → App 永远 `OutOfSync` 并反复把副本数改回去。

```yaml
spec:
  ignoreDifferences:
    - group: apps
      kind: Deployment
      jsonPointers:
        - /spec/replicas        # HPA 管的字段，不让 ArgoCD 对比
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    syncOptions: [RespectIgnoreDifferences=true]   # 3.x 必须显式加
```

**为什么 `selfHeal: true` 还要 ignore**：`selfHeal` 只在「集群状态偏离 git」时动作；不 ignore 的话 HPA 扩容也会被判定为偏离，然后被压回去，扩缩容直接失效。

## 5 自检

```bash
# ① 同步状态
kubectl -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status
# 看到什么算成功：Synced + Healthy

# ② 仓库连通（最常断的一跳）
kubectl -n argocd logs deploy/argocd-repo-server --tail=30 | grep -iE 'error|permission'
# 看到什么算成功：无 "repository not accessible" / "authentication required"

# ③ 忽略字段是否生效
kubectl -n argocd get application maven-helm-test -o jsonpath='{.spec.ignoreDifferences}'
# 看到什么算成功：输出含 /spec/replicas

# ④ 指标
curl -s http://argocd-metrics.argocd:8082/metrics | grep -c '^argocd_app_info'
# 看到什么算成功：数字 > 0

# ⑤ 手动同步一次（不改 git 也能验证链路）
argocd app sync maven-helm-test --server argocd.corp.local --insecure 2>/dev/null || \
  kubectl -n argocd patch application maven-helm-test --type merge \
  -p '{"operation":{"sync":{"revision":"HEAD"}}}'
# 看到什么算成功：status.operationState.phase = Succeeded
```

## 6 相关

- [argocd 说明](../01-guide/argocd-说明.md)
- [ArgoCD 忽略字段与 HPA](../07-config/ArgoCD忽略字段与HPA.md)
- [GitOps 与 ArgoCD](../08-design/GitOps与ArgoCD.md)
- [流水线与制品对接](../../../70-关联与对接/interop/07-config/流水线与制品对接.md)
- [kubernetes 对接](../../../10-平台基础/kubernetes/09-interop/kubernetes-对接.md)
