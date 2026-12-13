---
title: ArgoCD 使用手册
service: argocd
type: usage
env: [dev, test, prod]
version: 3.6.6
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/argocd/
---

# ArgoCD 使用手册

> 80% 的日常操作只有三件：**看状态、点同步、回滚**。先把这三个练熟，再做 §3 的高级任务。

## 1. 开始之前

```bash
kubectl -n argocd get pod | grep -v Running        # 应该为空
kubectl -n argocd get application                     # 看有几个应用
argocd version --client 2>/dev/null || echo "没装 CLI，用 Web UI"
```

**判据**：Pod 全 Running，`kubectl get application` 能列出 `maven-helm-dev` / `maven-helm-test`。

Web UI：`https://argocd.corp.local` → 用 Keycloak 账号登录，或 `admin` + `.env` 的 `ARGOCD_ADMIN_PASS`。

## 2. 第一次上手：看懂一个应用

### 第 1 步：看卡片

首页每张卡片三个信息：

| 位置 | 含义 | 正常 |
|---|---|---|
| 左上 | 应用名 | `maven-helm-dev` |
| 下方 | `SYNC STATUS` | `Synced`（绿）；`OutOfSync`（黄）表示 Git 与集群不一致 |
| 下方 | `HEALTH STATUS` | `Healthy`（绿）；`Degraded`（红）、`Progressing`（蓝转圈） |

**关键**：`Synced` 和 `Healthy` 是两件事。可能 `Synced`（清单应用了）但 `Degraded`（Pod 起不来）——这时问题在应用，不在 ArgoCD。

### 第 2 步：点进去看资源树

卡片 → 进入 Detail → 中央是资源树：`Deployment → ReplicaSet → Pod`、`Service`、`Ingress` 等。

**判据**：所有节点绿框。有红框就点它，右侧会显示具体错误。

### 第 3 步：看 diff（Git 想改成什么）

点 `APP DIFF` 按钮 → 显示 Git 与集群的差异。

**看到什么**：绿 `+` 是要新增，红 `-` 是要删除。**这一步能回答「为什么它一直 OutOfSync」**——往往是有个字段 Git 里没有、集群里有（比如手动加的 annotation）。

### 第 4 步：同步

点 `SYNC` → 弹窗里可以勾 `PRUNE`（删除 Git 里已移除的资源）和 `REPLACE`（强制替换）。

**建议**：首次同步只点 `SYNCHRONIZE`，不要勾 `PRUNE`。`PRUNE` 会真的删资源，勾错就删库。

**成功标志**：卡片变 `Synced` + `Healthy`，事件区出现 `Successfully synced`。

## 3. 日常任务

### 任务 A：把一个新版本部署上去（正常发布流程）

**不要手工改集群**。正确流程：

```bash
# ① 改 Git 里的 values（新镜像 tag）
cd ~/cicd && git checkout deploy
vim helm/maven-demo/values-dev.yaml      # image.tag: 1.2.7-<sha>
git commit -am "deploy(dev): maven-demo 1.2.7" && git push

# ② 等 ArgoCD 自动发现（默认 3 分钟轮询），或手动刷新
kubectl -n argocd annotate application maven-helm-dev \
  argocd.argoproj.io/refresh=normal --overwrite

# ③ 看结果
kubectl -n argocd get application maven-helm-dev -o jsonpath='{.status.sync.status}{" "}{.status.health.status}{"\n"}'
```

**成功标志**：`Synced Healthy`。

### 任务 B：回滚到上一个版本

**方式一（推荐）：Git revert**

```bash
git revert <坏的那个 commit>
git push
```

ArgoCD 会自动同步回旧状态，且历史上留痕。**这是唯一可审计的回滚方式**。

**方式二：UI 里 History 回滚**

`应用 → HISTORY AND ROLLBACK → 选一个 revision → ROLLBACK`。

**注意**：这只回滚「清单」，如果那次变更包含数据库 migration，数据回不去。有状态的产品要配合 `05-rollback/` 文档。

**方式三：kubectl 强制同步到某个 revision**

```bash
kubectl -n argocd patch application maven-helm-dev --type merge \
  -p '{"operation":{"sync":{"revision":"<commit sha>"}}}'
```

### 任务 C：应用一直 OutOfSync，但不想同步某个字段

典型场景：HPA 改了副本数，ArgoCD 看到 Git 里是 2、集群里是 5，一直报 OutOfSync。

在 Application 里加 ignoreDifferences：

```yaml
spec:
  ignoreDifferences:
  - group: apps
    kind: Deployment
    jsonPointers:
    - /spec/replicas
```

**成功标志**：刷新后变 `Synced`，且 HPA 缩容扩容不再被拉回。

详细规则见 [`07-config/ArgoCD忽略字段与HPA.md`](../07-config/ArgoCD忽略字段与HPA.md)。

### 任务 D：加一个新应用

```bash
cat <<'EOF' | kubectl apply -f -
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: demo-app
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://gitlab.corp.local/root/cicd.git
    targetRevision: deploy
    path: helm/maven-demo
    helm:
      valueFiles: [values-dev.yaml]
  destination:
    server: https://kubernetes.default.svc
    namespace: dev-app
  syncPolicy:
    automated: { prune: false, selfHeal: false }
EOF
kubectl -n argocd get application demo-app -w
```

**成功标志**：`Synced Healthy`。`prune: false` 是刻意的——首次上线不自动删。

### 任务 E：看谁改了什么（审计）

```bash
# 某应用最近的同步历史
kubectl -n argocd get application maven-helm-dev -o jsonpath='{range .status.history[*]}{.revision}{"  "}{.deployedAt}{"\n"}{end}'

# 谁触发的（看 events）
kubectl -n argocd get events --sort-by=.lastTimestamp | grep maven-helm-dev | tail -10
```

### 任务 F：repo-server 连不上 GitLab

```bash
kubectl -n argocd logs deploy/argocd-repo-server --tail=100 | grep -iE 'error|fatal|auth'
kubectl -n argocd get secret -l argocd.argoproj.io/secret-type=repository
```

**常见原因**：

| 日志 | 原因 | 修法 |
|---|---|---|
| `authentication required` | repo secret 的 token 过期 | 重新建 repo secret |
| `x509: certificate signed by unknown authority` | GitLab 是自签证书 | repo secret 加 `insecure: "true"` |
| `repository not found` | URL 或项目路径错 | 核对 `repoURL` |

### 任务 G：ApplicationSet 删除（UI 没有按钮）

**这是已知的官方前端缺失，不是故障**。用 CLI：

```bash
kubectl -n argocd get applicationsets
kubectl -n argocd delete applicationset <名字>
# 连带删除它生成的应用（默认有 ownerReferences 级联）
```

## 4. 权限与角色

| 角色 | 权限（`argocd-rbac-cm` 的 policy.csv 定义） |
|---|---|
| `role:admin` | 全部 |
| Keycloak 登录的普通用户 | 默认只读（`role:readonly`） |
| `ci-deployer`（Jenkins 用） | 能 patch Application，不能改 RBAC |

**`argocd-rbac-cm` 是易丢对象**：用 `install.yaml` 升级时会把它清空（policy.csv 786 字节 → 0），导致 SSO 用户全废。升级前后必须比对字节数。

## 5. 三条红线

1. **不要在 UI 里开 `PRUNE` 同步一个你没看过的 diff**。它会删掉集群里有、Git 里没有的所有资源——包括你不认识的。
2. **不要手工 `kubectl edit` 被 ArgoCD 管的资源**。开了 self-heal 会在 3 分钟内还原，没开则埋下「下次同步把它删掉」的雷。
3. **不要用 `install.yaml` 直接 `kubectl apply` 升级**。它会把 `argocd-cm` / `argocd-rbac-cm` 的空默认值覆盖上去。必须按 [`04-upgrade/ArgoCD-3.6.6升级.md`](../04-upgrade/ArgoCD-3.6.6升级.md) 的剥离方案做。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| `ComparisonError` | `kubectl -n argocd logs deploy/argocd-repo-server --tail=50` | 仓库不可达 / 路径不存在 / Helm 渲染失败 |
| 同步成功但 Pod 不起来 | `kubectl -n dev-app describe pod` | 应用问题，不是 ArgoCD |
| 一直 `Progressing` | 看 Deployment 的 `kubectl rollout status` | 镜像拉不下来 / 探针一直失败 |
| 登录 500 | `kubectl -n argocd logs deploy/argocd-server \| grep -i oidc` | Keycloak client 配置错 |
| 权限 403 | `kubectl -n argocd get cm argocd-rbac-cm -o yaml` | policy.csv 被清空 |

设计背景见 [`08-design/GitOps与ArgoCD.md`](../08-design/GitOps与ArgoCD.md)。
