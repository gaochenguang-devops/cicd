# 08 · ArgoCD 四环境隔离 + 灰度 + 审批落地实录

本文是"清单已经跑起来"的验收记录，不是设计稿。所有结论都在 192.168.200.12 单节点集群上实测过。

## 1. 文件布局

```
manifests/
├─ argocd/
│  ├─ 00-namespaces.yaml      # dev-app/test-app/staging-app/prod-app + ResourceQuota
│  ├─ 10-projects.yaml        # plat-dev / plat-test / plat-staging / plat-prod
│  ├─ 20-applicationset.yaml  # demo-auto(3 env) + demo-prod(手动)
│  └─ 30-rbac.yaml            # argocd-rbac-cm：role:dev / role:sre / role:prod-release
└─ rollouts/
   ├─ 00-crds.yaml            # rollouts/analysistemplates/clusteranalysistemplates
   │                          # + analysisruns/experiments（controller 运行期必写）
   └─ 10-controller.yaml      # ns/SA/ClusterRole/Binding/Deployment/Service
```

业务仓 `cicd-demo` 的 `deploy/`：

```
deploy/
├─ base/
│  ├─ rollout.yaml          # Rollout（无 trafficRouting 的 pause 灰度）
│  ├─ services.yaml         # stable(demo-nginx) + canary(demo-nginx-canary)
│  └─ kustomization.yaml
└─ overlays/
   ├─ dev/     # replicas 2，pause 20s，镜像 1.27-alpine
   ├─ test/    # replicas 2
   ├─ staging/ # replicas 3，两段 30s 观察
   └─ prod/    # replicas 3，pause{} 人工闸口 + AnalysisTemplate
```

## 2. 审批功能怎么实现（本方案的口径）

ArgoCD 没有"审批对象"，审批是三层拼出来的，缺一层就能绕过：

| 层 | 手段 | 管的是 | 清单位置 |
|---|---|---|---|
| Git | main 受保护 + MR approval / GitLab protected environment | 谁能改 prod 的渲染结果 | GitLab 项目设置（不在本仓） |
| ArgoCD | prod 模板无 `automated` + `syncWindows` deny + `manualSync: true` | 生产永远不会自己动 | `20-applicationset.yaml`、`10-projects.yaml` |
| ArgoCD RBAC | `role:prod-release` 只有 `get|sync|action/*`，`update`/`delete` 显式 deny | 能点同步，但改不了 Application 指向（防"偷偷换 ns/repo"） | `30-rbac.yaml` |
| Rollouts | `pause: {}` 空暂停 | 镜像已上但未放量，人工 Promote 才算通过 | `overlays/prod` |

留痕：Application 注解 `approval.policy` + ArgoCD notifications + Git commit + Rollout 事件（`RolloutStepCompleted`/`RolloutAborted`）。

**关键取舍**：生产用独立的 ApplicationSet（`demo-prod`），模板里根本不存在 `automated` 字段。这比"一个模板 + if/else 开关"更难被改错——结构上就不可能自动同步。

## 3. 实测结果

### 3.1 越界 namespace 被拒

`project: plat-prod` 的 Application 指到 `kube-system`：

```
InvalidSpecError: application destination server 'https://kubernetes.default.svc'
and namespace 'kube-system' do not match any of the allowed destinations in project 'plat-prod'
```

sync 状态直接 `Unknown`，一个对象都没落到 kube-system。

### 3.2 灰度 abort 自动回滚

dev 推 `nginx:1.27-alpine-broken`（不存在的 tag）：

| 时间 | 状态 | Pod |
|---|---|---|
| 同步后 | Progressing | stable 2/2 Running，canary 1 个 ErrImagePull |
| +60s | 超 progressDeadlineSeconds | canary ImagePullBackOff |
| 触发 | `RolloutAborted: ReplicaSet "demo-nginx-8585dc49b" has timed out progressing.` | canary RS 1→0 |
| 终态 | `phase=Degraded, status.abort=true` | stable 2/2 保持可用 |

推回 `1.27-alpine` 后：`Healthy`，事件 `Rollback to stable ReplicaSets`，旧 canary RS 保留 0 副本可查（revisionHistoryLimit 3）。

灰度期间 stable Service 始终指向旧 RS，所以 abort 时对外服务没断——这是"回滚"的实质。

### 3.3 四个环境现状

```
demo-dev       plat-dev       Synced  Healthy
demo-test      plat-test      Synced  Healthy
demo-staging   plat-staging   Synced  Healthy
demo-prod      plat-prod      OutOfSync Missing   # 正常，手动且未 sync
```

## 4. 踩过的坑（复现时别重踩）

1. `docker.io/argoproj/argo-rollouts:latest` 是 2021 年的 **v1.1.0**，在 K8s 1.32 上会卡死：informer 要 list `ingresses.extensions`，该 API 早已移除，metrics/healthz 端口永远不起。改用 `quay.io/argoproj/argo-rollouts:v1.8.1`（`argoprojlabs/argocd-rollouts` 匿名 401，`argoproj/argo-rollouts` 可拉）。
2. v1.8.1 的 flag 是驼峰 `--healthzPort`，`--healthz-port` 会 unknown flag 直接 crash。
3. controller 需要 `coordination.k8s.io/leases`，缺了报 `error retrieving resource lock`，Rollout 一条都不处理。
4. 无 trafficRouting 时 `scaleDownDelaySeconds`、`setCanaryScale`、`setWeight` 全部 InvalidSpec。灰度只能靠 `pause` + `progressDeadlineAbort`。
5. `progressDeadlineSeconds` / `progressDeadlineAbort` 在 **spec 顶层**，写在 `strategy.canary` 下会被静默忽略（controller 回落到默认 600s）。
6. AppProject 的 `syncWindows[].schedule` 是**字符串**；`permitOnlyProjectScopedResources` 在 3.x 已移除，等价语义靠 `clusterResourceWhitelist: []`。
7. CRD 无 schema 时 kustomize strategic-merge patch 会被拒，overlay 必须用 JSON6902。
8. ApplicationSet 模板里不能写 `prune: {{ .x }}`（YAML 解析阶段就被当成 flow map），布尔值只能写字面量。
9. 删旧 `demo-app` 时 ArgoCD 的 `resources-finalizer` 会级联清空 `demo` ns（本次 `demo-nginx` Deployment + NodePort 30081 已被清理）。要保留资源必须先摘 finalizer 或改 `spec.syncPolicy`。

## 5. 一条命令复现

```bash
kubectl apply -f manifests/rollouts/00-crds.yaml -f manifests/rollouts/10-controller.yaml
kubectl apply -f manifests/argocd/00-namespaces.yaml -f manifests/argocd/10-projects.yaml
kubectl apply -f manifests/argocd/20-applicationset.yaml -f manifests/argocd/30-rbac.yaml
kubectl -n argocd rollout restart deploy/argocd-server   # RBAC 生效
```

灰度演练：

```bash
# 1) 推坏镜像到 overlays/dev -> 等 60s -> 看 abort
kubectl -n dev-app get ro demo-nginx -o jsonpath='{.status.phase} {.status.abort}'
# 2) 推回好镜像 -> Healthy
```
