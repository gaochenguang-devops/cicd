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

## 6. 生产环境部署：怎么走、实测到哪一步

### 6.1 首次部署（已实测通过）

```bash
# 1. 平台侧一次性准备（与业务发布解耦，做一次就行）
kubectl apply -f manifests/rollouts/00-crds.yaml -f manifests/rollouts/10-controller.yaml
kubectl apply -f manifests/argocd/00-namespaces.yaml -f manifests/argocd/10-projects.yaml
kubectl apply -f manifests/argocd/20-applicationset.yaml -f manifests/argocd/30-rbac.yaml
kubectl -n argocd rollout restart deploy/argocd-server

# 2. 业务侧：先在 GitLab 上让 prod 清单经 MR 合并（审批第一层）
#    然后由 release manager 在 ArgoCD UI 点 demo-prod 的 SYNC（第二层）
#    等价命令行：
kubectl -n argocd patch app demo-prod --type merge \
  -p '{"operation":{"initiatedBy":{"username":"release-manager"},"sync":{"revision":"main","prune":false}}}'
```

实测结果：`Synced / Healthy`，prod-app 起 3 个 nginx（hash 5554bd6dc6），配额占用 `pods 3/20`。

**关键行为**：首次部署**跳过全部 canary steps**——没有 stable ReplicaSet 可比，Rollouts 直接按 replicas 拉起。所以"第一次上线看不到灰度闸口"是正常的，别误以为闸口失效。

### 6.2 第二次及以后的发布（手工闸口已实测）

改了一次 template（加 `release: v2` 标签）制造 revision 2，再手动 SYNC：

```
Rollout: Paused | CanaryPauseStep | step=0 | pauseConditions=[{"reason":"CanaryPauseStep"}]
App:     Synced | Suspended
```

此时 stable 3 个旧 Pod 仍在服务，新 revision 的 ReplicaSet 已建但 0 副本——这就是 `pause: {}` 的"人工 Promote 闸口"。

Promote（本机没装 kubectl-argo-rollouts 插件，用等价 patch）：

```bash
# 移除当前 pause 步骤 = 点 Promote
kubectl -n prod-app patch rollout demo-nginx --type=json \
  -p '[{"op":"replace","path":"/spec/strategy/canary/steps","value":[{"analysis":{"templates":[{"templateName":"demo-nginx-ready"}]}},{"pause":{}}]}]'
# 全部放行
kubectl -n prod-app patch rollout demo-nginx --type=json -p '[{"op":"replace","path":"/spec/strategy/canary/steps","value":[]}]'
```

实测：AnalysisRun 建出来了、Prometheus 查询 `Measurement Completed. Result: Successful`，但受两个限制，它在这套环境里只是"看着过了"：

1. **手写精简 CRD 下 `kubectl get analysisrun` 读不到 `.status`**（controller 日志说 `Patch status successfully`，对象里却是空的），排查/审计不可靠；
2. **没有 trafficRouting 时，canary ReplicaSet 一直 0 副本**，所谓"灰度期"新旧版本并没有并存跑流量，指标闸口验的不是新版本的业务表现。

→ 生产必须补齐：官方 install.yaml 的完整 CRD、Ingress/nginx 或 mesh 做 trafficRouting（`setWeight`/`setCanaryScale` 才允许）、真实业务指标（5xx 率 / P99 延迟），否则这套 prod 闸口是装饰。

### 6.3 生产与 demo 环境的 8 处差异（这条线必改）

| 项 | 本环境现状 | 生产要改成 |
|---|---|---|
| CRD | 手写精简、`preserve-unknown-fields` | 官方 `install.yaml` 的完整 schema |
| 控制器 | 1 副本、`quay.io/argoproj/argo-rollouts:v1.8.1` | ≥2 副本 + PDB + 反亲和；镜像 pin digest 并转存 Harbor |
| 镜像引用 | `newTag: 1.27-alpine` | `newDigest: sha256:...`（prod overlay 改成 digest） |
| 灰度模型 | pause + progressDeadlineAbort（副本级） | trafficRouting（nginx ingress canary annotation / istio）按权重放量 |
| 指标闸口 | KSM 就绪数（只能证明有 Pod） | 业务 5xx 率、P99、下游依赖错误率 |
| RBAC 组 | `corp-devs/corp-sre/corp-release-manager` 占位 | 换成 Keycloak 实际组名 + `scopes: [groups, email]` |
| 配额 | cpu req 2 / lim 4、mem 3Gi/6Gi | 按真实峰值 ×1.5 重算，并加 LimitRange 默认值 |
| 审批留痕 | Application 注解 + 事件 | 再接 notifications → 钉钉/飞书审批群，附 MR 链接与 commit |

### 6.4 回滚的三种口径

```bash
# 1) ArgoCD 回到上一个 Git 提交（改清单 = 回滚，最干净）
git revert <commit> && git push && 在 UI 点 SYNC

# 2) Rollouts 回到上个 revision（镜像层面，不走 Git）
kubectl -n prod-app patch rollout demo-nginx --type=json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/image","value":"<上一版镜像>"}]'
# 或 kubectl argo rollouts undo demo-nginx

# 3) 紧急止血：Rollout abort（保留 stable，不切新版本）
kubectl -n prod-app patch rollout demo-nginx --type=merge -p '{"spec":{"paused":true}}'
```

