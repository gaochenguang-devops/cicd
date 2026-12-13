---
title: ArgoCD 版本升级与 ApplicationSet 管理
service: argocd
type: upgrade
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-10
---

# ArgoCD 升级到 3.6.6与 ApplicationSet 管理

> 本文记录两件事：一是 **v3.5.9 → v3.6.6 的升级实操**（含一个会静默吃掉权限的坑），
> 二是 **ApplicationSet 在 Web UI 上为什么没有删除按钮** 的完整判定。
>
> 适用环境：`install.yaml` 直装的 ArgoCD（无 Helm release），namespace `argocd`，
> 前面挂了一层 nginx 中文代理 `argocd-zh-proxy`。
> 实测日期：2026-12-10。

---

## 1. 为什么 Web UI 上没有 ApplicationSet 的删除按钮

### 1.1 结论

**不是权限问题，也不是版本旧，是前端功能没做。**

ArgoCD 的 ApplicationSets 界面在 **v3.5.0** 引入，标注为 **alpha**。官方给出的能力清单只有四项：

- 列表页
- 资源树
- 状态栏与 Conditions 弹窗
- 侧滑面板（Summary / Manifest / Events / Preview）

官方文档同时写明：ApplicationSet 的增删改请通过 CLI 或 `kubectl` 完成。
也就是说这套 UI 从设计上就只做了「看」。

### 1.2 三层证据（本环境实测）

**第一层：RBAC 不是拦路虎**

```bash
# 注意 subresource 必须写成 <project>/<name> 双段，写单段 * 会得到假阴性 no
curl -s -H "Authorization: Bearer $TOK" \
  "http://192.168.200.12:30080/api/v1/account/can-i/applicationsets/delete/*/*"
```

实测返回 `{"value":"yes"}`。admin 有删除权限。

> 坑：这个接口如果写成 `can-i/applicationsets/delete/*`（只有一段），会返回
> `{"value":"no"}`，很容易误判成权限问题。必须两段。

**第二层：后端 API 支持删除**

用一个不存在的名字发 DELETE，看返回码就能区分「端点不存在」和「对象不存在」：

| 请求 | 返回 | 含义 |
|---|---|---|
| `DELETE /api/v1/applicationsets/__probe__`（不带 Content-Type） | `415` | 端点受理 DELETE，只是缺头 |
| `DELETE /api/v1/applicationsets/__probe__`（带 Content-Type） | `404` | 端点完全通，只是对象不存在 |
| `PATCH /api/v1/applicationsets/__probe__` | `405` | **单对象不支持修改** |
| `PUT /api/v1/applicationsets/__probe__` | `405` | **单对象不支持整体替换** |
| `DELETE /api/v1/applicationsets`（集合级） | `405` | 集合不支持 DELETE（正常） |

判定规则很干脆：

- `405 Method Not Allowed` = 这个端点没有该方法
- `415 Unsupported Media Type` = 有该方法，只是请求格式不对
- `404 Not Found` = 方法有了，走到了业务逻辑，只是对象不存在

所以：**DELETE 存在，PATCH/PUT 不存在。** 后端只实现了删除，没实现编辑。

**第三层：升级到最新版也没用**

v3.6.6（2026-12-10 发布，本文实测的最新版本）的 release notes 里没有任何
ApplicationSet UI 的新增能力，UI 仍标注 alpha，功能清单未变。

### 1.3 那要怎么删

```bash
# 方式一：kubectl
kubectl -n argocd delete applicationset demo-auto

# 方式二：argocd CLI
argocd appset delete demo-auto

# 方式三：本项目的封装脚本（带影响预演，见第 4 节）
./scripts/argocd/242-applicationset-manage.sh delete demo-auto          # 只预演
./scripts/argocd/242-applicationset-manage.sh delete demo-auto --yes    # 真删
```

### 1.4 删之前必须知道：这是三级连锁

删一个 ApplicationSet，默认会连锁两层：

```
ApplicationSet demo-auto
├─ Application demo-dev      → 删 Rollout/demo-nginx、Service/demo-nginx*  (dev-app)
├─ Application demo-test     → 删 Rollout/demo-nginx、Service/demo-nginx*  (test-app)
└─ Application demo-staging  → 删 Rollout/demo-nginx、Service/demo-nginx*  (staging-app)
```

本环境实测的影响面（`242 impact demo-auto` 的输出）：

```
  --- 会被连带删除的 Application ---
    demo-dev             plat-dev         dev-app
    demo-staging         plat-staging     staging-app
    demo-test            plat-test        test-app

  --- 这些 Application 当前管理的集群资源 ---
    [demo-dev]
      Service        demo-nginx                             dev-app
      Service        demo-nginx-canary                      dev-app
      Rollout        demo-nginx                             dev-app
    [demo-staging]  ... 同上
    [demo-test]     ... 同上
```

要保住业务，先给 ApplicationSet 打开保留开关，再删：

```bash
kubectl -n argocd patch applicationset demo-auto --type merge \
  -p '{"spec":{"syncPolicy":{"preserveResourcesOnDeletion":true}}}'
```

开了之后删 appset 只会删 Application 对象，集群里的 Rollout/Service 留在原地。

### 1.5 顺带一提：RBAC 也没给权限

即使哪天 UI 加了按钮，本环境的三个自定义角色一条 `applicationsets` 授权都没有：

```
role:dev          → applications get|sync @plat-dev/*, plat-test/*；logs get
role:sre          → applications get|sync @*；applications update @plat-dev/*, plat-staging/*
role:prod-release → applications get|sync @plat-prod/*；action/* @plat-prod/*；prod 的 delete/update 显式 deny
```

所以 SSO 用户点删除会落到 `policy.default: role:readonly` 上被拒。
要放开，得往 `argocd-rbac-cm` 加：

```yaml
p, role:sre, applicationsets, get|create|update|delete, *, allow
```

注意 project 字段只能写 `*`：`demo-auto` 的 `spec.template.spec.project` 是字面量
`{{.project}}`（goTemplate 未被求值），按 `plat-dev/*` 之类的精细授权永远匹配不上。

---

## 2. 升级实操：v3.5.9 → v3.6.6

### 2.1 版本选择

| 版本 | 日期 | 说明 |
|---|---|---|
| v3.5.9 | — | 3.5 线最新安全补丁，升级前的版本 |
| v3.6.3 | 2026-11-29 | 安全版本，修 7 个 CVE（同批：3.6.3 / 3.5.9 / 3.4.15） |
| v3.6.4 | — | — |
| v3.6.5 | — | **只打了 tag 没发布**：构建用的 Go base image 缺 `linux/ppc64le` 平台，无镜像无二进制 |
| **v3.6.6** | 2026-12-10 | 当前最新，纯 bug fix，含 v3.6.5 计划的全部改动 |

v3.6.6 修的东西里，与本环境直接相关的两条：

- `fix(ui): pass app project when loading repo revisions and Helm charts (#21816)`
  —— UI 里加载 Helm chart 版本列表时没带 project，`maven-helm-dev` 这类 Helm 应用会受影响
- `fix(controller): rewrite unchanged cache keys after Redis loses its data (#24492)`
  —— Redis 丢数据后控制器缓存状态不同步

### 2.2 升级前必须知道的 breaking change

v3.6 有一条会直接影响 Helm 应用的改动（来自安全修复 GHSA-v2hj-322q-6cg4）：

> `spec.source.helm.releaseName` 以前会经过 `--name-template` 传给 `helm template`，
> 现在**按字面量处理**，且必须满足：只含小写字母/数字/连字符/点，首尾是字母或数字，长度 ≤53。

也就是说，如果 releaseName 里写了 `{{ }}` 模板语法，升级后会渲染失败。

本环境核查结果：只有一个应用设了 releaseName，值 `maven-demo`，合规；不合规数量 0。

```bash
# 升级前自检
kubectl get application -A -o json | python3 -c '
import sys,json,re
d=json.load(sys.stdin); bad=[]
for i in d["items"]:
    for s in (i["spec"].get("sources") or [i["spec"].get("source") or {}]):
        rn=(s.get("helm") or {}).get("releaseName")
        if rn and (not re.fullmatch(r"[a-z0-9]([a-z0-9.-]{0,51}[a-z0-9])?", rn)):
            bad.append((i["metadata"]["name"], rn))
print("不合规:", bad or "无")'
```

### 2.3 【最关键】install.yaml 会静默吃掉你的 ConfigMap

官方 `install.yaml` 里带着 `argocd-cm`、`argocd-rbac-cm`、`argocd-cmd-params-cm`
的**空默认值**。直接 `kubectl apply` 会拿这些空值覆盖你的自定义内容。

**本次升级实际发生的损坏**（后续已修复）：

| ConfigMap / 键 | 升级前 | 升级后 | 后果 |
|---|---|---|---|
| `argocd-rbac-cm` `policy.csv` | 786 字节 | **0 字节** | 三个自定义角色 + 组映射全部消失，SSO 用户只剩 readonly |
| `argocd-rbac-cm` `scopes` | `[groups, email]` | **空** | 组映射彻底失效 |
| `argocd-cm` `log.level` | `debug` | 丢失 | 日志级别回到默认 |
| `argocd-cmd-params-cm` `server.log.level` | `debug` | 丢失 | 同上 |

`policy.default: role:readonly` 这条恰好因为和文件里的默认值相同而"幸存"，
但 `policy.csv` 空了，等于所有角色定义都没了——这是最容易被忽略的一击：
Web 能登录、admin 能用，看起来一切正常，只有 SSO 用户会莫名其妙什么都干不了。

**正确做法**：apply 之前把这三个 CM 从清单里摘掉。见第 3 节的脚本，
核心逻辑是：

```bash
# 从 install.yaml 分离出文档，丢掉 kind: ConfigMap 且名字是 argocd-cm /
# argocd-rbac-cm / argocd-cmd-params-cm 的那三段，其余保留
python3 - install.yaml install-noconfig.yaml <<'PY'
import sys, re
src, dst = sys.argv[1], sys.argv[2]
docs = re.split(r'(?m)^---\s*$', open(src, encoding="utf-8").read())
keep = []
for d in docs:
    m = re.search(r'(?m)^kind:\s*ConfigMap\s*$', d)
    n = re.search(r'(?m)^  name:\s*(\S+)\s*$', d)
    if m and n and n.group(1) in ("argocd-cm", "argocd-rbac-cm", "argocd-cmd-params-cm"):
        continue
    keep.append(d)
open(dst, "w", encoding="utf-8").write("\n---\n".join(keep))
PY

kubectl apply -n argocd --server-side --force-conflicts -f install-noconfig.yaml
```

### 2.4 为什么必须 `--server-side`

CRD 的 `kubectl.kubernetes.io/last-applied-configuration` annotation 会超过
256KB 上限，client-side apply 直接失败。实测报错形如：

```
metadata.annotations: Too long: must have at most 262144 bytes
```

`--force-conflicts` 也是必须的：清单改用 server-side apply 后，会和旧的
client-side 记录冲突。会看到这条 warning，属正常：

```
Warning: failed to migrate kubectl.kubernetes.io/last-applied-configuration
for Server-Side Apply. This is non-fatal and will be retried next time you apply.
```

### 2.5 实际升级记录

```
v3.5.9  →  v3.6.3  →  v3.6.6
```

第一次升到 v3.6.3 后才发现 v3.6.6 已于当日发布（GitHub API 在本机不通，
用 `releases/latest` 的 302 重定向才拿到真实版本号），于是再升一档。

两次 apply 都是 57 个资源对象，耗时约 40 秒完成 apply，组件滚动约 60 秒收敛。

**最终镜像清单**：

| 组件 | 镜像 |
|---|---|
| application-controller (StatefulSet) | `quay.io/argoproj/argocd:v3.6.6` |
| server / repo-server / applicationset-controller / notifications-controller | `quay.io/argoproj/argocd:v3.6.6` |
| dex | `ghcr.io/dexidp/dex:v2.46.0`（从 v2.45.1 升） |
| redis | `public.ecr.aws/docker/library/redis:8.10.1-alpine`（从 8.2.3 升） |
| zh-proxy | `nginx:1.27-alpine`（未动） |

**升级前后关键指标对比**：

| 项目 | 升级前 | 升级后 |
|---|---|---|
| `/api/version` | v3.5.9 | v3.6.6 |
| CRD 数量（argoproj.io） | 8 | 8（无丢失） |
| Application | 4 个 | 4 个，状态逐行一致 |
| ApplicationSet | 1 个（demo-auto） | 1 个（未受影响） |
| AppProject | 5 个（default + 4 个 plat-*） | 5 个 |
| 仓库凭据 Secret | 3 个 | 3 个 |
| `argocd-server` ClusterIP | `10.101.14.25` | `10.101.14.25`（**没变**，中文层硬编码继续有效） |
| 中文代理层首页 | 200，注入 zh-cn.js | 200，注入次数 1 |
| Dex connector | oidc / keycloak | 保留 |

`argocd-server` 的 ClusterIP 不变这点很重要：`argocd-zh-proxy` 的 nginx 配置里
`proxy_pass http://10.101.14.25:80;` 是**硬编码 IP**，不是 Service 名。
如果哪天重建 Service 导致 IP 变了，中文层会 502，需要同步改配置。

**Application 状态**（升级前后完全一致，未受任何影响）：

```
NAME             SYNC     HEALTH     PROJECT
demo-dev         Synced   Degraded   plat-dev
demo-staging     Synced   Healthy    plat-staging
demo-test        Synced   Healthy    plat-test
maven-helm-dev   Synced   Healthy    default
```

`demo-dev` 的 Degraded 是历史遗留（`Rollout/demo-nginx` 2 副本仅 1 可用，
`dev-app` 的 ResourceQuota 已用 `limits.cpu 3900m/4000m`），与本次升级无关。

### 2.6 一个不影响功能的观察

`/api/v1/version` 返回 `404 Not Found`——**这个端点本来就不存在**，
不是故障。查版本用 `/api/version`（无 v1）：

```bash
curl -s http://192.168.200.12:30080/api/version
# {"Version":"v3.6.6"}
```

---

## 3. 升级脚本 `241-argocd-upgrade.sh`

把上面所有步骤固化成幂等脚本，核心价值是**自动剥离三个 ConfigMap**。

```bash
./241-argocd-upgrade.sh check              # 看当前版本 / 最新版本 / 自定义配置现状
./241-argocd-upgrade.sh plan  v3.6.6       # 下载 + 服务端预演，不改集群
./241-argocd-upgrade.sh apply v3.6.6       # 备份 → 剥离 CM → apply → 滚动 → 校验
./241-argocd-upgrade.sh verify             # 升级后体检
./241-argocd-upgrade.sh rollback           # 打印回滚步骤
```

`apply` 的流程和每一步的作用：

1. **备份** 到 `/root/argocd-backup-<时间戳>/`：三个 CM、applications、
   applicationsets、appprojects、workloads、repo-secrets、CRD 快照。约 2.3MB。
2. **下载** 目标版本 install.yaml 到 `/tmp/`，校验镜像 tag 存在。
3. **剥离** `argocd-cm` / `argocd-rbac-cm` / `argocd-cmd-params-cm` 三段。
4. **apply** 剩余部分，`--server-side --force-conflicts`，统计 `serverside-applied`。
5. **等滚动** 6 个 Deployment + 1 个 StatefulSet。
6. **兜底校验** 若 `policy.csv` 意外变短，自动从备份 patch 回去并重启组件。

实测输出（`apply v3.6.6`）：

```
== 正式 apply（必须 --server-side：CRD 超 256KB annotation 上限） ==
  OK   已提交 57 个资源对象（错误行 0）
  argocd-server                          deployment "argocd-server" successfully rolled out
  argocd-repo-server                     deployment "argocd-repo-server" successfully rolled out
  ...
  sts/argocd-application-controller      partitioned roll out complete: 1 new pods have been updated...
  OK   policy.csv 完好（848 字节）
```

> 踩坑记录：脚本第一版在 apply 之后用 `grep -v` 过滤输出，全部行被过滤掉时
> `grep` 返回 1，配合 `set -o pipefail` 直接把脚本打断了——apply 成功了但后续
> 滚动等待和校验没跑。现在管道末尾兜了 `|| true`。

### 3.1 回滚

```bash
# 1. 重新 apply 旧版本的 install.yaml
curl -fsSL https://raw.githubusercontent.com/argoproj/argo-cd/v3.5.9/manifests/install.yaml \
  -o /tmp/argocd-v3.5.9.yaml
kubectl apply -n argocd --server-side --force-conflicts -f /tmp/argocd-v3.5.9.yaml

# 2. 把备份里的自定义配置 apply 回去
BK=/root/argocd-backup-20261210-165941
kubectl apply -f $BK/cm-argocd-cm.yaml
kubectl apply -f $BK/cm-argocd-rbac-cm.yaml
kubectl apply -f $BK/cm-argocd-cmd-params-cm.yaml

# 3. 重启受影响的组件
kubectl -n argocd rollout restart deploy/argocd-server deploy/argocd-repo-server
kubectl -n argocd rollout restart sts/argocd-application-controller
```

Application / ApplicationSet / AppProject 不用单独恢复——升级过程不改它们，
它们还活在 etcd 里。备份里的对应文件只用于比对差异。

---

## 4. ApplicationSet 管理脚本 `242-applicationset-manage.sh`

```bash
./242-applicationset-manage.sh list                  # 列表 + 生成器类型
./242-applicationset-manage.sh show demo-auto        # 概要：project / 目标 / 生成器 / 条件
./242-applicationset-manage.sh children demo-auto    # 它生成了哪些 Application
./242-applicationset-manage.sh impact demo-auto      # 删除影响面（只读）
./242-applicationset-manage.sh preserve demo-auto    # 开 preserveResourcesOnDeletion
./242-applicationset-manage.sh delete demo-auto      # 预演，不真删
./242-applicationset-manage.sh delete demo-auto --yes # 真删
./242-applicationset-manage.sh disable demo-auto     # 暂停调谐（不删任何东西）
```

`children` / `impact` 的实现细节：找子 Application 时**不能靠 label**。
本环境实测没有 `argocd.argoproj.io/application-set-name` 这个 label，
只能读 Application 的 `ownerReferences`：

```bash
kubectl -n argocd get application -o json | python3 -c '
import sys,json
name="demo-auto"
for i in json.load(sys.stdin).get("items",[]):
    for o in (i["metadata"].get("ownerReferences") or []):
        if o.get("name")==name: print(i["metadata"]["name"])'
```

第一版脚本用 label 查，得到空列表，会让人误判「删这个 appset 没影响」——
这个 bug 很危险，已修。

`delete` 的执行顺序是先删子 Application 再删 ApplicationSet，
避免 generator 在删除过程中又把 Application 重建出来。

---

## 5. 命令速查

```bash
# 版本
curl -s http://192.168.200.12:30080/api/version
kubectl -n argocd get deploy argocd-server -o jsonpath='{.spec.template.spec.containers[0].image}'

# 组件与镜像
kubectl -n argocd get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[0].image}{"\n"}{end}'

# 配置是否完好（升级后必查四项）
kubectl -n argocd get cm argocd-rbac-cm -o jsonpath='{.data.policy\.csv}' | wc -c
kubectl -n argocd get cm argocd-rbac-cm -o jsonpath='{.data.scopes}{"\n"}'
kubectl -n argocd get cm argocd-cm -o jsonpath='{.data.dex\.config}' | wc -c
kubectl -n argocd get cm argocd-cmd-params-cm -o jsonpath='{.data.server\.insecure}{"\n"}'

# 中文层是否还能通（ClusterIP 变了就会 502）
kubectl -n argocd get cm argocd-zh-proxy -o jsonpath='{.data.nginx\.conf}' | grep proxy_pass
kubectl -n argocd get svc argocd-server -o jsonpath='{.spec.clusterIP}{"\n"}'

# ApplicationSet 的删除能力判定
curl -s -o /dev/null -w "%{http_code}\n" -X DELETE \
  -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' \
  http://192.168.200.12:30080/api/v1/applicationsets/__probe__
# 405 = 端点不支持删除；404 = 端点支持，只是对象不存在
```

---

## 6. 版本速记

| 需求 | 结论 |
|---|---|
| 想在 Web 上删 ApplicationSet | 做不到，v3.6.6 也不行，用 CLI 或脚本 |
| 想升级 ArgoCD | 用 `241-argocd-upgrade.sh apply <version>`，别直接 apply 官方 install.yaml |
| 升级后 SSO 用户全废 | 查 `argocd-rbac-cm` 的 `policy.csv` 字节数，多半被空 ConfigMap 覆盖了 |
| Helm 应用在 UI 里加载不出 chart 版本 | v3.6.6 修了（#21816） |