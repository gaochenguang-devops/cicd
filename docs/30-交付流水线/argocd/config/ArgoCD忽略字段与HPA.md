---
title: ArgoCD 忽略字段：让 HPA 管副本、Git 管其他
service: argocd
type: config
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-13
---

# ArgoCD 忽略字段：让 HPA 管副本、Git 管其他

> 场景：Helm chart 里写着 `replicas: 1`，HPA 把它扩到 3，ArgoCD 认为「Git 说 1，集群是 3」→ 显示 OutOfSync；开了 `selfHeal` 就来回打架。
> 本文给出经过实测的配置，以及三个选项各管什么（很多人只加 `ignoreDifferences`，结果发版时副本数还是被打回 1）。

## 1. 结论先看

在 Application 上加两段，缺一不可：

```yaml
spec:
  ignoreDifferences:
    - group: apps
      kind: Deployment
      jsonPointers: ["/spec/replicas"]
    - group: apps
      kind: StatefulSet
      jsonPointers: ["/spec/replicas"]
  syncPolicy:
    syncOptions:
      - RespectIgnoreDifferences=true     # 关键：让「同步」也尊重这份忽略清单
```

- `ignoreDifferences` 只影响 **diff 判定**：有了它，HPA 改副本数不再让应用变 OutOfSync，`selfHeal` 也就不会被触发。
- `RespectIgnoreDifferences=true` 影响 **apply 行为**：同步时不会把 Git 里的 `replicas` 写回去。没有这一行，一次「全量同步」（比如发新镜像版本）就会把 HPA 扩出来的副本数按回 1。

## 2. 本环境实测（ArgoCD v3.6.6，2026-12-13）

实验对象 `maven-helm-dev`（Deployment `maven-gitops-dev/maven-demo-dev`，Git 里 `replicas: 1`），通过 ArgoCD API 真实触发 sync：

| 配置 | 操作 | 同步后 replicas | 结论 |
|---|---|---|---|
| 仅 `ignoreDifferences` | 手动扩到 2，等 90s（selfHeal 窗口） | 2 | 不打架，`selfHeal` 不触发 |
| 仅 `ignoreDifferences` + `ApplyOutOfSyncOnly` | API 触发同步 | 2 | Deployment 被判 Synced，压根没 apply |
| 仅 `ignoreDifferences`（无 `ApplyOutOfSyncOnly`） | 全量同步 | **1** | 副本数被打回，HPA 白扩 |
| `ignoreDifferences` + `RespectIgnoreDifferences=true` | 全量同步 | 3 | 副本数保留 |

**一句话**：如果你只靠 `ApplyOutOfSyncOnly=true` 侥幸没出事，等哪天有别的字段变了（换镜像 tag 一定会变），那次同步就会连 `replicas` 一起 apply。所以 `RespectIgnoreDifferences` 必须加。

复现脚本：`scripts/gitops/10-ignore-replicas.sh`、`11-verify-respect-ignorediff.sh`、`14-fullsync-resets-replicas.sh`。

## 3. 三种写法，按范围选

### 3.1 单个 Application（最常用）

```bash
kubectl -n argocd patch applications.argoproj.io maven-helm-dev --type merge -p '
{"spec":{
  "ignoreDifferences":[{"group":"apps","kind":"Deployment","jsonPointers":["/spec/replicas"]}],
  "syncPolicy":{"syncOptions":["CreateNamespace=true","ApplyOutOfSyncOnly=true","RespectIgnoreDifferences=true"]}}}'
```

注意 `syncOptions` 是**整体替换**的数组，patch 时必须把原有的选项一起写上，否则会被覆盖掉。

### 3.2 用 ApplicationSet 批量下发

```yaml
spec:
  template:
    spec:
      ignoreDifferences:
        - group: apps
          kind: Deployment
          jsonPointers: ["/spec/replicas"]
      syncPolicy:
        syncOptions:
          - RespectIgnoreDifferences=true
```

### 3.3 全局生效（改 argocd-cm，慎用）

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: argocd-cm
  namespace: argocd
data:
  resource.customizations.ignoreDifferences.all: |
    managedFieldsManagers:
      - kube-controller-manager
    jsonPointers:
      - /spec/replicas
  resource.compareoptions: |
    ignoreAggregatedRoles: true
```

全局写法对所有 Application 生效，适合「集群里所有工作负载的副本数都归 HPA」的团队；如果只有部分服务上 HPA，别用全局，否则那些真该由 Git 控副本数的服务会失去保护。

## 4. 什么字段用哪种匹配方式

`jsonPointers` 适合固定路径；`jqPathExpressions` 适合「列表里挑某一项」；`managedFieldsManagers` 适合「谁改的就忽略谁的字段」。

```yaml
ignoreDifferences:
  # 副本数：HPA 管
  - group: apps
    kind: Deployment
    jsonPointers: ["/spec/replicas"]
  # HPA 自己写进去的注解，有时会让 HPA 资源本身 OutOfSync
  - group: autoscaling
    kind: HorizontalPodAutoscaler
    jqPathExpressions:
      - .metadata.annotations["autoscaling.alpha.kubernetes.io/conditions"]
  # Argo Rollouts 的副本数归 rollout controller
  - group: argoproj.io
    kind: Rollout
    jsonPointers: ["/spec/replicas"]
  # 由 kube-controller-manager 写入的字段一律不比
  - group: apps
    kind: Deployment
    managedFieldsManagers: ["kube-controller-manager"]
```

## 5. 更彻底的做法：Git 里干脆不写 replicas

`ignoreDifferences` 是「事后忽略」，更干净的是「根本不声明」：

- Helm chart 里把 `replicaCount` 去掉（或用 `{{- if not .Values.autoscaling.enabled }}replicas: ...{{- end }}` 包起来）；
- HPA 的 `minReplicas/maxReplicas` 写进 Git，`replicas` 交给控制器。

这样 Git 与集群没有可比的 `replicas` 字段，天然不冲突。缺点是历史模板改动大，存量应用用 `ignoreDifferences` 更快。

## 6. 验证与排障

```bash
# 看 diff 里还有没有 replicas
kubectl -n argocd get applications.argoproj.io maven-helm-dev -o jsonpath='{.status.sync.status}'

# 手动扩一把，观察 60~90s（selfHeal 默认 3 分钟一次全量比较，实际更短）
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=3
kubectl -n maven-gitops-dev get deploy maven-demo-dev -o jsonpath='{.spec.replicas}'
```

- 仍然 OutOfSync：确认 `kind`/`group` 拼对（`Deployment` 不是 `deployment`），并且 HPA 扩的是同一个工作负载；`kubectl -n argocd get app <name> -o yaml | grep -A5 ignoreDifferences`。
- 发版后副本数被打回 1：漏了 `RespectIgnoreDifferences=true`。
- 加了之后 `replicas` 在 UI 上仍显示差异：ArgoCD UI 有缓存，点 Refresh（`argocd.argoproj.io/refresh: hard` 注解）再看。
- 用了 `ServerSideApply=true` 的环境：`RespectIgnoreDifferences` 是必须项，SSA 会把整个对象重算一遍，忽略清单不生效就会覆盖字段。

## 7. 相关影响

`RespectIgnoreDifferences` 只对 `ignoreDifferences` 里列出的字段生效，不会影响其他字段的同步；`prune`、`selfHeal` 语义不变。本环境两个 Application（`maven-helm-dev` / `maven-helm-test`）已按第 2 节配置并验证 `sync=Synced`。