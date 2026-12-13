---
title: Kubernetes 使用手册
service: kubernetes
type: usage
env: [dev, test, prod]
version: 1.32.13
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/infra/
---

# Kubernetes 使用手册

> 读者假设：知道 `ssh`，没写过 YAML。全部命令在 `ssh root@192.168.200.12` 之后执行。

## 1. 开始之前

```bash
kubectl get nodes          # 必须是 Ready
kubectl get ns | wc -l     # 本环境 46 个左右
kubectl top node           # 能出数字说明 metrics-server 正常
```

**判据**：节点 `Ready`、`kubectl top` 有输出。任一不满足先看 §6。

先记住三件事，能省掉 80% 的困惑：

1. **几乎所有命令都要 `-n <命名空间>`**。不加就默认 `default`，那里什么都没有。
2. **`describe` 看原因，`logs` 看内容**。Pod 起不来八成在 `describe` 的 Events 里。
3. **单节点，不要 `drain`**。见 §5 红线。

## 2. 第一次上手：5 分钟看明白集群在跑什么

### 第 1 步：看全貌

```bash
kubectl get pods -A | grep -v Running
```

**看到什么**：正常情况下只剩几行 `Completed`（一次性 Job）。如果有 `CrashLoopBackOff` / `Pending`，记下 namespace 和名字。

### 第 2 步：看某个产品

```bash
kubectl -n jenkins get all
kubectl -n jenkins get pvc
```

**看到什么**：`deploy/jenkins 1/1`、`svc/jenkins ClusterIP`、`pvc/jenkins-home Bound`。三个都正常，这个产品就是健康的。

### 第 3 步：看一个 Pod 的细节

```bash
kubectl -n jenkins describe pod -l app=jenkins | tail -30
```

**重点看**：`Events:` 段。`Started` / `Created container` 是正常；`FailedMount` / `ImagePullBackOff` / `OOMKilled` 是问题。

### 第 4 步：看日志

```bash
kubectl -n jenkins logs deploy/jenkins --tail=50
kubectl -n jenkins logs deploy/jenkins -f          # 实时跟
```

### 第 5 步：进容器

```bash
kubectl -n jenkins exec -it deploy/jenkins -- bash
```

进不去（镜像没有 bash）时改用 `sh`；再不行说明镜像里连 shell 都没有（如 distroless），只能看日志。

## 3. 日常任务

### 任务 A：部署一个新应用（最简版）

```bash
kubectl create ns demo
kubectl -n demo create deployment web --image=harbor.corp.local/library/nginx:1.27-alpine
kubectl -n demo expose deployment web --port=80 --target-port=80
kubectl -n demo get pod,svc
```

**成功标志**：`deployment.apps/web created`，Pod `1/1 Running`。

注意：`harbor.corp.local` 需要节点能解析这个域名（CoreDNS 已配好 `corp.hosts`），且 Harbor 项目要允许匿名拉或配了 imagePullSecret。

### 任务 B：改一个 Deployment 的镜像版本

```bash
kubectl -n demo set image deploy/web web=harbor.corp.local/library/nginx:1.29-alpine
kubectl -n demo rollout status deploy/web --timeout=180s
```

**成功标志**：`successfully rolled out`。失败就 `kubectl -n demo rollout undo deploy/web` 退回去。

### 任务 C：重启一个产品（配置改完不生效时）

```bash
kubectl -n elk rollout restart deploy/kibana
kubectl -n elk rollout status deploy/kibana --timeout=300s
```

**什么时候用**：改了 ConfigMap / Secret，但应用不会自动重载。**这是本环境最常见的「改了没生效」原因**。

StatefulSet 用 `kubectl -n elk rollout restart sts/elasticsearch`（会按序号逐个重启，单副本就是停一次）。

### 任务 D：看谁在吃 CPU / 内存

```bash
kubectl top pod -A --sort-by=memory | head -10
kubectl top node
```

**判据**：节点内存使用率 > 85% 要注意，> 92% 随时可能 OOM。本环境长期在 78~92% 区间（35G 里跑了 100+ Pod）。

### 任务 E：查某个 IP 是哪个 Pod

```bash
kubectl get pod -A -o wide | grep 10.244.150.40
```

**什么时候用**：告警里出现 `10.244.x.x:端口`，需要定位到具体 Pod。

### 任务 F：给节点打标签 / 看污点（单节点场景基本不用，但要会查）

```bash
kubectl get node --show-labels
kubectl describe node pxe-boot-test-1 | grep -A3 Taints
```

### 任务 G：清掉一个卡住的 Pod

```bash
kubectl -n <ns> delete pod <name> --grace-period=0 --force
```

**只在** Pod 处于 `Terminating` 超过 5 分钟、且确认对应 Deployment 会重建时使用。force 删除不会通知容器优雅退出，可能留下数据不一致。

## 4. 权限与角色

| 身份 | 权限 |
|---|---|
| root + `/etc/kubernetes/admin.conf` | cluster-admin，能做任何事 |
| Jenkins 的 `ci-deployer` ServiceAccount | 仅 `dev-app`/`test-app`/`prod-app` 的 deploy/patch/delete + 读 secrets |
| 普通用户 | 无 kubeconfig，进不来 |

**没有多租户隔离**。谁拿到 admin.conf 谁就是集群管理员。

## 5. 三条红线

1. **不要在单节点上 `kubectl drain`**。
   `drain` 会把节点上所有 Pod 驱逐出去，但单节点没有别的地方可调度 → 全站宕机，且 `drain` 会卡在「等待 Pod 驱逐」不动。要维护节点就 `systemctl stop kubelet` 直接停，接受全站中断。

2. **不要 `kubectl delete ns` 一个在用的命名空间**。
   删 ns 会级联删掉里面所有资源（含 PVC）。很多 PVC 是 `local` StorageClass，删了数据就真没了，没有回收站。

3. **不要直接 `kubectl edit` 生产环境正在用的 Deployment 又忘了改回去**。
   本环境有 ArgoCD 管理部分应用，手工改动会被它自动同步回去，表现为「我明明改了，过两分钟又变回去」。要改就改 Git 里的清单。

## 6. 我卡住了去哪查

| 症状 | 命令 | 大概率原因 |
|---|---|---|
| `kubectl` 连不上 | `crictl ps \| grep -E 'apiserver\|etcd'` | 静态 Pod 挂了，看 `/var/log/pods/kube-system_kube-apiserver-*` |
| Pod `Pending` | `describe pod` 看 Events | 资源不足（requests 要不到）或 PVC 没绑上 |
| Pod `ContainerCreating` 很久 | `describe pod` | 拉镜像慢 / 挂卷失败（Longhorn 异常） |
| Pod `CrashLoopBackOff` | `logs --previous` | 应用自己起不来，看上一轮日志的报错 |
| `ImagePullBackOff` | `describe pod` 看具体错误 | 镜像名错 / Harbor 证书 / 没配 pull secret |
| 节点 `NotReady` | `systemctl status kubelet containerd` | kubelet 或运行时挂了 |
| `kubectl top` 无数据 | `kubectl -n kube-system get pod \| grep metrics` | metrics-server 挂了 |

更系统的排障见 [`06-runbook/环境体检与容量基线.md`](../06-runbook/环境体检与容量基线.md)。
