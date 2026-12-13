---
title: Rancher 使用手册
service: rancher
type: usage
env: [dev, test, prod]
version: 2.13.3
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/rancher/
---

# Rancher 使用手册

> 用 Rancher 干四件 kubectl 要打一堆字的事：**看日志、进容器、改副本、装 chart**。加一个「它自己挂了」的修法。

## 1. 开始之前

```bash
kubectl -n cattle-system get pod
# 期望：rancher-xxx 1/1、rancher-webhook-xxx 1/1
curl -sk -o /dev/null -w '%{http_code}\n' https://rancher.corp.local/dashboard   # 200
helm -n cattle-system list                                                       # rancher 2.13.3
```

**判据**：两个 Pod 都 Running、`/dashboard` 返回 200。

登录：`https://rancher.corp.local` → `admin` / `.env` 的 `RANCHER_ADMIN_PASS`。

**界面语言**：Rancher 按浏览器 `Accept-Language` 自动选。要中文就用中文浏览器，或在右下角切换。

## 2. 第一次上手：从首页找到某个 Pod 的日志（3 分钟）

### 第 1 步：进对集群

首页 `Cluster Management` → 点 `local`。

**注意**：`local` 是 Rancher 自己所在的集群，**本环境只有这一个**。点其它集群会报连不上。

### 第 2 步：按 namespace 找

左侧 `Cluster → Workloads → Pods` → 顶部 `Namespace` 下拉选目标（如 `prod-app`）。

**看到什么**：Pod 列表，含状态、重启次数、CPU/内存、所在节点。

**判据**：状态列全 `Running`；重启次数非 0 的要留意。

### 第 3 步：看日志

点 Pod 名 → `Logs` 标签（或 Pod 行右侧 `⋮` → `View Logs`）。

| 控件 | 作用 |
|---|---|
| 容器下拉 | 多容器 Pod（含 istio-proxy、otel-collector）选哪个 |
| `Follow` | 实时跟随（相当于 `kubectl logs -f`） |
| `Download` | 导出当前日志 |
| 搜索框 | 前端过滤，**不是服务端搜索** |

**注意**：Rancher 的日志是**从 K8s API 实时拉的**，只保留当前容器生命周期内的量（默认限流）。**要查历史日志去 Kibana**，Rancher 查不到。

### 第 4 步：进容器执行命令

Pod 详情页右上 `Execute Shell`（或 `⋮` → `Execute Shell`）。

**看到什么**：浏览器里的终端，直接是容器内 shell。

**常用**：

```bash
# 容器里
env | grep -i otel           # 看注入的环境变量
cat /etc/resolv.conf         # 看 DNS
wget -qO- localhost:8080/health   # 自检
```

**注意**：`distroless` 镜像没有 shell，点了会报 `exec: "sh": not found`。这不是 Rancher 的问题。

## 3. 日常任务

### 任务 A：改副本数

`Workloads → Deployments` → 找到目标 → `⋮` → `Edit` → 改 `Replicas` → `Save`。

**注意**：如果这个 Deployment 由 **ArgoCD 管理**，改了会被 ArgoCD 同步回去（除非配了 `ignoreDifferences`）。**要长期改就改 Git 里的 values**。

```bash
kubectl -n argocd get application -o wide    # 看哪些是 ArgoCD 管的
```

### 任务 B：重启一个服务

`Workloads → Deployments` → `⋮` → `Redeploy`。

**等价于** `kubectl rollout restart`。**会滚动重建，不断服务**（多副本时）。

### 任务 C：装一个 Helm chart

左侧 `Apps → Charts` → 搜 chart（如 `longhorn`）→ `Install`：

| 字段 | 填什么 |
|---|---|
| Namespace | 建议 `Create new` |
| Chart Version | 选具体版本，**不要选 latest** |
| Values | YAML 编辑或表单 |

**判据**：`Apps → Installed Apps` 里出现，状态 `Deployed`。

**风险**：Rancher 装的 chart 和 `helm` 命令装的是同一套（存在 `cattle-system` 的 secret 里）。**混用会导致 `helm list` 看不到或冲突**。建议：**要么全程用 Rancher，要么全程用 helm 命令**。

### 任务 D：看节点的磁盘和容量

`Cluster → Nodes` → 每行有 CPU/内存/Pod 数进度条。

**看磁盘**：`Cluster → Nodes` → 点节点 → `Conditions` 和 `Metrics`。Rancher 的磁盘信息有限，**准确的要查 node-exporter**：

```bash
curl -sk --get https://prometheus.corp.local/api/v1/query \
  --data-urlencode 'query=100-(node_filesystem_avail_bytes{mountpoint="/"}/node_filesystem_size_bytes{mountpoint="/"}*100)' \
  | jq -r '.data.result[] | "\(.metric.instance)\t\(.value[1])%"'
```

### 任务 E：加一个用户并给集群权限

`☰ → Users & Authentication → Users` → `Create`。

然后 `Cluster → Members` → `Add` → 选用户 → 角色：

| 角色 | 权限 |
|---|---|
| Cluster Owner | 全部 |
| Cluster Member | 读写资源 |
| Cluster Viewer | 只读 |
| Project Member | 只在某个 Project 内 |

**建议**：给开发 `Cluster Viewer` 就够看日志和状态了。

### 任务 F：Rancher 打不开 / 什么都创建不了

**先分清两种故障**：

```bash
kubectl -n cattle-system get pod
kubectl -n cattle-system get validatingwebhookconfiguration | grep rancher
kubectl -n cattle-system logs deploy/rancher --tail=50 | grep -iE 'error|panic'
```

| 现象 | 原因 | 修法 |
|---|---|---|
| 页面 502 | `rancher` Pod 挂了 | 看 logs，常见 OOM |
| 能开但**创建任何资源都失败** | `rancher-webhook` 挂了，准入拒绝一切 | 重启 webhook（见下） |
| 一直转圈 | 后端连不上 K8s API | 查 ServiceAccount token |
| 看不到集群 | `cattle-cluster-agent` 未就绪 | 重启它 |

**「什么都创建不了」的救命命令**（webhook 挂了会卡死整个集群的写入）：

```bash
# 先删 webhook 配置，解除阻塞
kubectl delete validatingwebhookconfiguration rancher.cattle.io --ignore-not-found
kubectl delete mutatingwebhookconfiguration rancher.cattle.io --ignore-not-found

# 再把 webhook 拉起来（helm 会重建配置）
kubectl -n cattle-system rollout restart deploy/rancher-webhook
kubectl -n cattle-system rollout status deploy/rancher-webhook --timeout=180s
```

**判据**：webhook Pod Running 且 `kubectl get validatingwebhookconfiguration | grep rancher` 又出现了。

**这不是常规操作**：它会让 Rancher 的准入校验短暂失效，只在你确实被卡住、无法创建任何资源时用。

### 任务 G：从 Rancher 里看某个服务的完整 YAML

`Workloads → Deployments` → 点名字 → 右上 `Edit YAML`。

**用途**：快速复制一份现成配置，或核对某个字段有没有生效。

**注意**：在这里改等于直接改集群，**ArgoCD 会检测到 OutOfSync**。查可以，改要谨慎。

## 4. 权限与角色

| 层级 | 角色 |
|---|---|
| 全局 | Administrator / Standard User |
| Cluster | Owner / Member / Viewer |
| Project | Owner / Member / Read Only |
| Namespace | 继承 Project |

**`admin` 是全局管理员**，能改任何东西。日常操作用自己的账号 + `Cluster Viewer`。

## 5. 三条红线

1. **不要在 Rancher 里改 ArgoCD 管理的资源**。改了会被同步回去，而且中间这段时间集群状态与 Git 不一致，排查时极易误判。
2. **不要删 `local` 集群**。它是 Rancher 自己所在的集群，删了等于把管理台自己拆了（且不可恢复，只能重装）。
3. **不要混用 Rancher 装 chart 和 `helm` 命令装 chart**。两边状态不一致时，升级会失败且报错含糊。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| 502 | `logs deploy/rancher` | Pod 挂 |
| 创建资源全失败 | `get validatingwebhookconfiguration` | webhook 挂 |
| 看不到集群 | `get pod -n cattle-system` | cluster-agent 未就绪 |
| 登录 401 | `kubectl -n cattle-system get secret` | 密码错 / 被锁 |
| 装了 chart 但 `helm list` 没有 | `helm -n <ns> list -a` | Rancher 存在别的 ns |
| 改副本被还原 | `kubectl -n argocd get app` | ArgoCD 同步 |

图文版详细操作见 [`06-runbook/Rancher使用手册.md`](../06-runbook/Rancher使用手册.md)。
