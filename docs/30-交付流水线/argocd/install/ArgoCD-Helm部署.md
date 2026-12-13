---
title: ArgoCD 用 Helm Chart 部署应用
service: argocd
type: install
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-10
---

# ArgoCD 用 Helm Chart 部署应用

> 场景：应用代码和 Helm chart 都在 `demo-maven` 仓库里，希望 ArgoCD 直接读这个 chart 完成部署，而不是让 Jenkins 跑 `helm upgrade`。
>
> 本文记录在本环境的完整实施、验证数据，以及四个必须知道的坑。

## 1. 现在的两条部署路径

本环境其实有两条并行的部署链路，先分清楚，否则容易改错地方：

| | 路径 A（既有） | 路径 B（本文新增） |
|---|---|---|
| 仓库 | `root/cicd-demo` | `root/demo-maven` |
| 内容 | `deploy/overlays/<env>` 下的纯 YAML 清单 | `helm/maven-demo` 下的 Helm chart |
| ArgoCD 怎么处理 | 当作目录直接 apply（Kustomize 风格） | 跑 `helm template` 渲染后再 apply |
| 谁在写这些文件 | CI 流水线构建后写回 `deploy` 分支 | 开发者提交，chart 随代码一起走版本 |
| Application | `demo-dev` / `demo-test` / `demo-staging` / `demo-prod` | `maven-helm-dev` |
| 目标命名空间 | `dev-app` / `test-app` / `staging-app` / `prod-app` | `maven-gitops` |
| 部署对象 | `Rollout/demo-nginx`（Argo Rollouts 灰度对象） | `Deployment/maven-demo` |

**为什么要开路径 B**：路径 A 里 chart 是在 Jenkins 侧渲染的（`helm upgrade --install`），ArgoCD 只看到渲染结果，**看不到 chart 本身**。这带来两个问题：chart 里的模板逻辑改了，ArgoCD 的 diff 显示不出来；`helm history` 和 ArgoCD 的 revision 历史是两套账本，回滚时对不上。

路径 B 把 chart 交给 ArgoCD 渲染，`helm template` 的结果直接就是 ArgoCD 的 desired state，一套账本。

## 2. chart 长什么样

`demo-maven` 仓库的 `helm/maven-demo/`：

```
helm/maven-demo/
├── Chart.yaml              # name: maven-demo, version: 1.0.0, appVersion: 1.0.0
├── values.yaml             # 默认值（基底）
├── values-dev.yaml         # dev 覆盖：replicaCount 1、DEPLOY_ENV dev
├── values-test.yaml
├── values-prod.yaml
└── templates/
    ├── _helpers.tpl        # 命名与标签约定
    ├── deployment.yaml
    ├── service.yaml
    └── NOTES.txt
```

三个关键点，决定了后面所有的坑：

**① `fullnameOverride` 写死**

```yaml
fullnameOverride: maven-demo
```

`_helpers.tpl` 里的 `maven-demo.fullname` 直接返回这个值，所以资源名**永远是** `maven-demo`，改 release name 也改不了。

Chart 里注释写得很清楚：

> 名字固定为 maven-demo：Deployment 的 spec.selector 不可变，历史 Deployment 的 selector 就是 app=maven-demo，这里必须保持一致，否则 helm upgrade 会报 "field is immutable"。

**这条注释是 chart 为了兼容历史资源做的妥协，代价是它只能部署一次到同一个命名空间。** 同一个命名空间里放不下第二份。

**② 版本参数的位置**

```yaml
image:
  repository: 192.168.200.12:30090/apps/maven-demo
  tag: ""        # 留空时用 .Chart.AppVersion
```

`tag` 留空意味着默认用 `appVersion: 1.0.0`——但 Harbor 里没有 `1.0.0` 这个 tag（真实 tag 是 `1.0.64-1125220f4d83` 这种构建号）。**不覆盖就会 ImagePullBackOff**。

**③ pod template 只有 `app` 一个标签**

```yaml
template:
  metadata:
    labels:
      app: {{ include "maven-demo.fullname" . }}
```

没有 `version`、没有 `canary-group`、没有 `sidecar.istio.io/proxyCPULimit` 注解。这三个正好是上一轮 Istio 灰度演练依赖的东西。

**结论：这个 chart 部署到 `dev-app` 会把 Istio 演练的环境冲掉。** 这是本文选择新命名空间的直接原因。

## 3. 前置条件

### 3.1 ArgoCD 要能访问这个仓库

ArgoCD 的仓库凭据是**一个 URL 一个 Secret**，不会用 A 仓库的凭据去匹配 B 仓库。本环境已有两个：

```bash
$ kubectl -n argocd get secret -l argocd.argoproj.io/secret-type=repository
gitlab-repo-creds  -> http://192.168.200.12/root/cicd-demo.git  (git/root)
repo-podinfo       -> http://192.168.200.12/root/podinfo.git     (git/root)
```

`demo-maven` 得单独加一个：

```bash
kubectl -n argocd create secret generic repo-demo-maven \
  --from-literal=type=git \
  --from-literal=url="http://192.168.200.12/root/demo-maven.git" \
  --from-literal=username=root \
  --from-literal=password='<GitLab 密码>' \
  --from-literal=project=default \
  --dry-run=client -o yaml \
  | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml \
  | kubectl apply -f -
```

`argocd.argoproj.io/secret-type=repository` 这个 label 是必须的——没有它 ArgoCD 不认为这是仓库凭据，界面上也看不到。

### 3.2 AppProject 必须允许这个仓库

本环境有四个隔离项目，每个项目锁死了仓库和命名空间：

```bash
$ kubectl -n argocd get appproject -o json | ...
  plat-dev      destinations=[{"namespace":"dev-app","server":"https://kubernetes.default.svc"}]
                sourceRepos=['http://192.168.200.12/root/cicd-demo.git']
```

**四个 plat-\* 项目的 `sourceRepos` 都只允许 `cicd-demo.git`**，指向 `demo-maven.git` 会被直接拒绝：

```
application repo http://192.168.200.12/root/demo-maven.git is not permitted in project 'plat-dev'
```

两个选择：把 `demo-maven.git` 加进某个项目的 `sourceRepos`，或者用 `default` 项目。本文用 `default`（`destinations: *`、`sourceRepos: *`），不动那四套隔离规则——因为那套规则是给"四环境隔离"这个安全目标设计的，为了加一个 Helm 演示去放宽它不划算。

### 3.3 目标命名空间要有镜像拉取凭据

chart 里写死了：

```yaml
imagePullSecrets:
  - name: harbor-regcred
```

而 `192.168.200.12:30090/apps` 是 private 项目，必须认证。新命名空间里没有这个 Secret，得从 `dev-app` 复制过去。

**这里是第一个坑，见第 6 节。**

### 3.4 配额

`dev-app` 的 `ResourceQuota env-quota` 已经用到 `limits.cpu 3900m / 4000m`，只剩 100m。一个 Pod 的 request 是 50m/64Mi、limit 是 500m/512Mi，**放不进去**。

新命名空间 `maven-gitops` 没有配额限制，所以能起来。这也说明：真要往受配额约束的命名空间部署，得先算清楚 chart 里 `resources` 的总和。

## 4. 实施

### 4.1 Application 清单

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: maven-helm-dev
  namespace: argocd
spec:
  project: default
  source:
    repoURL: http://192.168.200.12/root/demo-maven.git
    targetRevision: main
    path: helm/maven-demo          # ← chart 目录，不是仓库根
    helm:
      releaseName: maven-demo
      valueFiles:
        - values-dev.yaml
      parameters:
        - name: image.tag
          value: 1.0.66-1125220f4d83
        - name: managedBy
          value: argocd
  destination:
    server: https://kubernetes.default.svc
    namespace: maven-gitops
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ApplyOutOfSyncOnly=true
      - PrunePropagationPolicy=foreground
```

三个字段容易写错：

**`path` 必须指向含 `Chart.yaml` 的目录。** 写 `helm` 不行，写仓库根（`.`）也不行，会报 `chart.yaml file is missing`。

**`releaseName` 决定 `.Release.Name`。** 它影响 `_helpers.tpl` 渲染出的 `app.kubernetes.io/instance` 标签和 `helm.sh/chart` 注解。不写的话 ArgoCD 会用 Application 名（`maven-helm-dev`），标签就变了。这里显式写 `maven-demo` 是为了和其他环境的标签保持一致。

**`valueFiles` 是相对 `path` 的。** `values-dev.yaml` 就是 `helm/maven-demo/values-dev.yaml`，不需要写全路径。

### 4.2 为什么用 valueFiles + parameters 混用

- `valueFiles: [values-dev.yaml]` —— 环境级差异（副本数、环境变量）跟着 Git 走，改了就生效
- `parameters` —— 每次构建都变的镜像 tag 放这里

**为什么不把 `image.tag` 写进 `values-dev.yaml`**：那个文件 `dev-app` 的 Jenkins 部署也在用（`helm upgrade -f values-dev.yaml --set image.tag=...`）。改它会影响另一条链路，而且 tag 每构建一次就变，写进 Git 就是给仓库刷垃圾提交。

### 4.3 执行

```bash
bash scripts/argocd/240-argocd-helm-deploy.sh          # 全流程，幂等
bash scripts/argocd/240-argocd-helm-deploy.sh status   # 只看状态
bash scripts/argocd/240-argocd-helm-deploy.sh tag 1.0.65-1125220f4d83   # 改版本
bash scripts/argocd/240-argocd-helm-deploy.sh down     # 删 Application
```

【实测】首次创建后 **25 秒**进入 `Synced/Healthy`：

```
$ kubectl -n argocd get application maven-helm-dev
NAME             SYNC     HEALTH    REV
maven-helm-dev   Synced   Healthy   1125220f4d83b7536819c559f9e0d00814407c81
```

ArgoCD 渲染出的资源就两个：

```
   Service      maven-demo    Synced
   Deployment   maven-demo    Synced
```

## 5. 验证

### 5.1 参数真的生效了吗

光看 `Synced` 不够，要确认 Helm 参数确实进了渲染结果：

```bash
kubectl -n maven-gitops get deploy maven-demo -o jsonpath='{.spec.template.spec.containers[0].image}'
kubectl -n maven-gitops get deploy maven-demo -o jsonpath='{.metadata.labels.managed-by}'
kubectl -n maven-gitops get deploy maven-demo -o jsonpath='{.metadata.annotations.argocd\.argoproj\.io/tracking-id}'
```

【实测】

```
镜像        : 192.168.200.12:30090/apps/maven-demo:1.0.66-1125220f4d83
managed-by  : argocd                                       ← 覆盖了 chart 默认的 jenkins
tracking-id : maven-helm-dev:apps/Deployment:maven-gitops/maven-demo
```

`managed-by` 从 `jenkins` 变成 `argocd`，证明 `parameters` 覆盖生效了——这个字段是 chart 模板里的 `.Values.managedBy`，能变说明渲染时吃到了参数。

`tracking-id` 注解是 ArgoCD 打的标记，它靠这个判断资源归属。**手动删了这个注解，ArgoCD 就会认为资源不属于自己，prune 时不会删它，selfHeal 也不管它。**

### 5.2 功能验证

```bash
kubectl -n maven-gitops run curl-verify --image=curlimages/curl:8.12.1 --restart=Never --rm -i --quiet \
  --overrides='{"spec":{"containers":[{"name":"curl-verify","image":"curlimages/curl:8.12.1","command":["curl","-s","http://maven-demo:8080/"],"resources":{"requests":{"cpu":"50m","memory":"64Mi"},"limits":{"cpu":"200m","memory":"128Mi"}}}]}}'
```

【实测】

```json
{"app":"maven-demo","version":"1.0.66-1125220f4d83","env":"dev","total":71.09}
```

`env: dev` 来自 `values-dev.yaml` 的 `DEPLOY_ENV`，`version` 来自 `parameters` 的 `image.tag`——两个来源都在响应体里体现出来了，这是最省事的验证方式。

### 5.3 selfHeal 验证

gitops 的核心承诺是"集群状态会被拉回 Git 描述的样子"。测两次：

**改副本数：**

```bash
kubectl -n maven-gitops scale deploy maven-demo --replicas=3
kubectl -n argocd annotate application maven-helm-dev argocd.argoproj.io/refresh=normal --overwrite
```

【实测】

```
手动改后: 3
[5s]  replicas=3
[10s] replicas=1      ← 拉回
```

**删 Service：**

```bash
kubectl -n maven-gitops delete svc maven-demo
```

【实测】5 秒内自动重建，`Service/maven-demo` 回到 `Synced`。

注意 `refresh=normal` 是**手动触发一次比对**。不触发的话要等 ArgoCD 的默认轮询周期（180 秒）。生产上靠 GitLab webhook 可以做到秒级，本环境 `demo-maven` 还没配 webhook。

### 5.4 版本升级

```bash
kubectl -n argocd patch application maven-helm-dev --type=json \
  -p '[{"op":"replace","path":"/spec/source/helm/parameters/0/value","value":"1.0.66-1125220f4d83"}]'
```

【实测】整个过程约 **20 秒**：

```
[5s]  image 还是 1.0.64，ready=1     ← 滚动刚开始，旧 Pod 还在服务
[10s] image 已变 1.0.66，ready=1
[20s] 新 Pod 1/1 Running，health=Healthy
```

升级后的响应：

```json
{"app":"maven-demo","version":"1.0.66-1125220f4d83","env":"dev","total":71.09}
```

**中途会短暂看到 `health=Progressing`、新 Pod `ready=false`**，这是正常的：chart 里 readinessProbe 有 `initialDelaySeconds: 8`，加上拉镜像的时间，十几秒才就绪。这段时间旧 Pod 还在接流量，服务不断。

## 6. 四个坑

### 坑 1：复制 harbor-regcred 会双重 base64

第一次复制用的是：

```bash
DC=$(kubectl -n dev-app get secret harbor-regcred -o jsonpath='{.data.\.dockerconfigjson}')
kubectl -n maven-gitops create secret generic harbor-regcred \
  --type=kubernetes.io/dockerconfigjson --from-literal=.dockerconfigjson="$DC"
```

报错：

```
The Secret "harbor-regcred" is invalid: data[.dockerconfigjson]: Invalid value:
"<secret contents redacted>": invalid character 'e' looking for beginning of value
```

原因：Secret 的 `.data` 里存的**已经是 base64**，`jsonpath` 取出来是那串 base64 文本；`--from-literal` 会再编码一次，结果是双重编码。API server 解码后拿到的是 base64 字符串而不是 JSON，第一个字符是 `e`（`eyJhdXRocyI6...` 的 `e`），所以报 `invalid character 'e'`。

**这个坑隐蔽的地方在于：即使 Secret 是坏的，Pod 照样能起来**——因为镜像在节点上已有缓存，`imagePullPolicy: IfNotPresent` 直接用本地镜像，根本不去拉。等你换一个没缓存的 tag，才会突然 ImagePullBackOff，回头查半天。

正确做法是解一次再导入：

```bash
kubectl -n dev-app get secret harbor-regcred -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d > /tmp/dc.json
# 校验一下确实是 JSON
python3 -c 'import json;json.load(open("/tmp/dc.json"))'
kubectl -n maven-gitops create secret generic harbor-regcred \
  --type=kubernetes.io/dockerconfigjson --from-file=.dockerconfigjson=/tmp/dc.json
```

或者直接用 `kubectl get secret -o yaml | sed 's/namespace: dev-app/namespace: maven-gitops/'`，但那样要清理 `resourceVersion`/`uid`，不如上面干净。

### 坑 2：AppProject 的 sourceRepos 是硬限制

见 3.2。用 `plat-*` 项目必然失败。想复用隔离项目就得把仓库加进 `sourceRepos`：

```bash
kubectl -n argocd patch appproject plat-dev --type=json \
  -p '[{"op":"add","path":"/spec/sourceRepos/-","value":"http://192.168.200.12/root/demo-maven.git"}]'
```

但这样 `plat-dev` 就能部署任意来自 `demo-maven` 的资源到 `dev-app`，隔离边界变宽了。本文选择不改。

### 坑 3：`fullnameOverride` 让 chart 没法复用

见第 2 节。这个 chart 的定位是"给我这一个应用用的"，不是"通用 chart 模板"。想在一个集群里部署多个副本，只能：

- 换命名空间（本文的做法）
- 或者改 chart，把 `fullnameOverride` 变成 `values` 里的可选项（但这会改变 selector，得删了重建）

### 坑 4：readinessProbe 让升级看起来像失败

升级时 ArgoCD 会短暂显示 `Progressing`，`kubectl get pod` 会看到新 Pod `READY 0/1`。这不是失败，是 `initialDelaySeconds: 8` 加镜像拉取时间。

急着判断成功会误判。看 `deploy.status.updatedReplicas` 和 `readyReplicas` 更准：

```bash
kubectl -n maven-gitops get deploy maven-demo -o jsonpath='{.status.updatedReplicas}/{.status.readyReplicas}{"\n"}'
```

## 7. 如果要接管 dev-app 的 maven-demo

本文没有接管，因为代价明确：

| 影响 | 说明 |
|---|---|
| Helm release 冲突 | `dev-app` 有 `helm list` 里的 `maven-demo` release，ArgoCD 接管后两套 owner 会互相删 Pod |
| Istio 灰度失效 | chart 不产出 `version`/`canary-group` 标签，`DestinationRule` 的 subset 会选空；也不产出 sidecar 资源注解 |
| 配额不足 | 剩 100m，Pod 起不来 |

真要接管，步骤是这样（**没执行，仅方案**）：

1. 把 chart 的 pod template 标签补齐（`version`、`canary-group`），资源注解加进去 —— 这是改 chart，影响 test/prod
2. 或者改用 `podAnnotations` / 额外的 overlay values 传入这些字段（chart 已支持 `podAnnotations`，但标签不支持，得改模板）
3. `helm uninstall maven-demo -n dev-app`（**会删掉 Deployment 和 Service**，业务中断）
4. 扩配额，或先缩掉 v2
5. 把 Application 的 `destination.namespace` 改成 `dev-app`
6. 同步后重新验证 Istio 那一套（`istioctl x describe`、灰度权重）

**第 3 步会造成业务中断**，所以这不是一个"顺手做掉"的操作。如果目标只是"让 Jenkins 不再管 maven-demo"，更稳的路径是：先把 chart 改造好（补标签和注解），在 `test-app` 上切换验证，最后再动 `dev-app`。

## 8. 命令速查

```bash
# 看 Application
kubectl -n argocd get application maven-helm-dev -o yaml
kubectl -n argocd get application maven-helm-dev -o jsonpath='{.status.sync.status} {.status.health.status}'

# 立刻触发一次 Git 比对（不等 180 秒轮询）
kubectl -n argocd annotate application maven-helm-dev argocd.argoproj.io/refresh=normal --overwrite

# 看 ArgoCD 渲染出的最终清单（排查"为什么集群里是这个样子"）
kubectl -n argocd get application maven-helm-dev -o json \
  | python3 -c 'import sys,json;d=json.load(sys.stdin);[print(r["kind"],r["name"]) for r in d["status"]["resources"]]'

# 对比渲染结果和集群实际（找漂移）
kubectl -n argocd get application maven-helm-dev -o jsonpath='{.status.sync.status}'
# OutOfSync 就是有漂移，界面上点 Diff 看具体差异

# 改镜像版本
kubectl -n argocd patch application maven-helm-dev --type=json \
  -p '[{"op":"replace","path":"/spec/source/helm/parameters/0/value","value":"<tag>"}]'

# 回滚到上一个 ArgoCD revision
kubectl -n argocd get application maven-helm-dev -o jsonpath='{.status.history[*].id}'
# 界面上 History → 选版本 → Rollback

# 强制同步
kubectl -n argocd patch application maven-helm-dev --type=merge \
  -p '{"operation":{"sync":{"revision":"main"}}}'
```

## 9. 现状

| 项 | 值 |
|---|---|
| Application | `maven-helm-dev`（project `default`） |
| 源 | `http://192.168.200.12/root/demo-maven.git`，`main` 分支，`helm/maven-demo` |
| 渲染参数 | `values-dev.yaml` + `image.tag=1.0.66-1125220f4d83` + `managedBy=argocd` |
| 目标 | `maven-gitops` 命名空间 |
| 状态 | Synced / Healthy |
| 实际副本 | 1 个 Pod，镜像 `1.0.66-1125220f4d83` |
| 自动同步 | 开（prune + selfHeal） |
| 触发方式 | 轮询（180 秒）；未配 webhook |

`dev-app` 的 `maven-demo` **完全没动**，仍由 Jenkins 的 Helm release 管理，Istio 灰度和 mTLS 配置保持原样。