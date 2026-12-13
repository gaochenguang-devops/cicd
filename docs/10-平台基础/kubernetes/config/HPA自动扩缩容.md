---
title: HPA 自动扩缩容：安装、配置与实测
service: kubernetes
type: config
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-13
---

# HPA 自动扩缩容：安装、配置与实测

> 环境快照：K8s **v1.32.13**，单节点 `pxe-boot-test-1`（16 核 / 37GiB，max-pods 250），metrics-server **v0.7.2** 已运行，HPA API 为 `autoscaling/v2`。
> 本文所有数字都来自 2026-12-13 的两轮真机测试，不是估算。

## 1. 先说结论

**K8s 的 HPA 不需要"安装"** —— 它是 `kube-controller-manager` 里的一个内置控制器，`autoscaling/v2` API 由 apiserver 直接提供。真正需要装的是它的**数据源**：metrics-server。本集群 metrics-server 早已就绪，所以本次做的是"补上 HPA 对象 + 压测验证 + 把它挂到真实业务上"。

实测结果：

| 场景 | 目标 | 实测过程 | 结论 |
|---|---|---|---|
| A 演示负载 `hpa-demo/cpu-burner` | CPU 60%，1→5 | 打满单核 → 1 副本 989% → **15s 扩到 3** → **再 15s 扩到 5**；改空闲后 **5→2→1** | 扩容/缩容链路完全通 |
| B 真实应用 `test-app/maven-demo` | CPU 70%，1→3 | 空闲 2% → 压测 **266%** → **2 副本**（15s）→ **3 副本**（再 30s）→ 负载摊薄到 27~41% → 撤压后 **3→2→1** | 真实 Java 应用可自动扩缩 |
| B 的意外 | — | 首次扩容**失败**：`exceeded quota: env-quota, requested: limits.cpu=1500m, used: 2900m, limited: 4` | HPA 会被 ResourceQuota 卡住，必须一起算 |

一句话记住 HPA 的三个前提：**容器有 `requests.cpu`**、**metrics-server 能出数**、**扩出来的副本真的能调度**（配额/节点资源够）。

---

## 2. 它是怎么工作的

```
 kubelet(cAdvisor)  ──15s──►  metrics-server  ──►  metrics.k8s.io/v1beta1 (Aggregation APIService)
                                                            │
                                        ┌───────────────────┘
                                        ▼
                      kube-controller-manager 里的 HPA 控制器（默认每 15s 算一次）
                                        │
                      desired = ceil( 当前副本 × 当前指标 / 目标指标 )
                                        │
                                        ▼
                         Deployment.spec.replicas  ──► ReplicaSet ──► Pod
```

- **metrics-server** 只负责"采集 + 聚合"，把每个 Pod/节点的 CPU、内存用量通过 Aggregation API 暴露成 `kubectl top` 和 `metrics.k8s.io` 能读的数据。它**不存历史**，要历史看 Prometheus。
- **HPA 控制器** 周期读指标、按公式算目标副本数、写 `scale` 子资源。写副本数是它的唯一动作，Pod 怎么起是 ReplicaSet 的事。
- **它只扩不"等"**：克隆出来的 Pod 要经过调度、拉镜像、就绪探针才算数，这段时间负载仍在老 Pod 上，所以扩容有滞后。

---

## 3. 安装与校验

### 3.1 第一步：确认 metrics-server 在跑（必做）

```bash
kubectl -n kube-system get deploy metrics-server
kubectl top nodes          # 能出数字，说明采集链路通
kubectl top pods -A | head
```

`kubectl top` 报 `error: Metrics API not available` 就是 metrics-server 没起来或 APIService 没注册，HPA 一定不工作。

本集群现状（可直接对照）：

```bash
kubectl -n kube-system get deploy metrics-server \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}{.spec.template.spec.containers[0].args}{"\n"}'
```

```
192.168.200.12:30090/apps/metrics-server:v0.7.2
["--kubelet-preferred-address-types=InternalIP"
 "--kubelet-insecure-tls"
 "--metric-resolution=15s"
 "--cert-dir=/tmp"
 "--secure-port=10250"]
```

这几个参数各自的作用（换集群重装时照抄）：

| 参数 | 为什么必须有 |
|---|---|
| `--kubelet-insecure-tls` | kubeadm 自签 kubelet 证书，metrics-server 默认会校验并失败（`x509: cannot validate certificate`）。内网集群用它跳过校验。 |
| `--kubelet-preferred-address-types=InternalIP` | 集群节点名可能不是 DNS 可解析的（本机叫 `pxe-boot-test-1`），强制用 IP 连 kubelet 的 10250。 |
| `--metric-resolution=15s` | 采集间隔，默认 60s。调到 15s HPA 反应更快，代价是 kubelet 多一点点开销。 |
| `--cert-dir=/tmp` + `--secure-port=10250` | 容器内可写目录 + 固定端口，避免和 hostNetwork 冲突。 |

### 3.2 如果集群里还没有 metrics-server（从零安装）

离线环境用 Harbor 里的镜像，完整清单：

```yaml
apiVersion: v1
kind: ServiceAccount
metadata: {name: metrics-server, namespace: kube-system}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: {name: system:aggregated-metrics-reader}
rules:
  - apiGroups: ["metrics.k8s.io"]
    resources: ["pods", "nodes"]
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: system:metrics-server}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: system:metrics-server}
subjects:
  - {kind: ServiceAccount, name: metrics-server, namespace: kube-system}
---
# system:metrics-server 这个 ClusterRole 用于读 node/pod 元数据，kubeadm 集群默认不存在，需要自己建
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: {name: system:metrics-server}
rules:
  - apiGroups: [""]
    resources: ["nodes/metrics", "nodes/stats", "pods", "nodes"]
    verbs: ["get", "list", "watch"]
---
apiVersion: apiregistration.k8s.io/v1
kind: APIService
metadata: {name: v1beta1.metrics.k8s.io}
spec:
  service: {name: metrics-server, namespace: kube-system}
  group: metrics.k8s.io
  version: v1beta1
  insecureSkipTLSVerify: true
  groupPriorityMinimum: 100
  versionPriority: 100
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: metrics-server, namespace: kube-system, labels: {k8s-app: metrics-server}}
spec:
  replicas: 1
  selector: {matchLabels: {k8s-app: metrics-server}}
  template:
    metadata: {labels: {k8s-app: metrics-server}}
    spec:
      serviceAccountName: metrics-server
      priorityClassName: system-cluster-critical
      hostNetwork: true          # 单节点 + 自签场景最省事，避免 Pod 网段不通 kubelet
      containers:
        - name: metrics-server
          image: harbor.corp.local/library/metrics-server:v0.7.2
          args:
            - --kubelet-preferred-address-types=InternalIP
            - --kubelet-insecure-tls
            - --metric-resolution=15s
            - --cert-dir=/tmp
            - --secure-port=10250
          ports: [{containerPort: 10250, name: https}]
          resources:
            requests: {cpu: 50m, memory: 100Mi}
            limits: {cpu: 300m, memory: 300Mi}
---
apiVersion: v1
kind: Service
metadata: {name: metrics-server, namespace: kube-system, labels: {k8s-app: metrics-server}}
spec:
  selector: {k8s-app: metrics-server}
  ports: [{port: 443, targetPort: https}]
```

装完必须验三件事，缺一条 HPA 就是废的：

```bash
kubectl -n kube-system rollout status deploy/metrics-server
kubectl get apiservice v1beta1.metrics.k8s.io          # 期望 Available=True
kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes | head -c 200
```

### 3.3 第二步：确认 HPA 控制器参数（一般不用改）

```bash
kubectl -n kube-system get pod -l component=kube-controller-manager \
  -o jsonpath='{.items[0].spec.containers[0].command}'
```

本集群没有显式配置，全部走默认值，这组默认值就是你看到的"慢"和"抖"的根源：

| 默认参数 | 值 | 含义 |
|---|---|---|
| `--horizontal-pod-autoscaler-sync-period` | 15s | 多久算一次 |
| `--horizontal-pod-autoscaler-tolerance` | 0.1 | 指标偏差 10% 以内不动作（防抖） |
| `--horizontal-pod-autoscaler-downscale-stabilization` | 5m | 缩容前要看 5 分钟窗口内的最大推荐值 |
| `--horizontal-pod-autoscaler-initial-readiness-delay` | 30s | 新 Pod 就绪后 30s 内的指标不当真 |
| `--horizontal-pod-autoscaler-cpu-initialization-period` | 5m | 新 Pod 启动 5 分钟内的 CPU 不参与计算 |

> 也就是说：**扩容 15~30s 见效，缩容默认要等 5 分钟**。这不是故障，是设计。业务要更快的缩容，在 HPA 的 `behavior.scaleDown.stabilizationWindowSeconds` 里单独调，不要去改集群级参数。

### 3.4 第三步：装 HPA 对象

HPA 是命名空间级资源，直接 `apply` 即可，本次留在仓库里的清单：

```
manifests/hpa/
├── 00-hpa-demo.yaml            # 演示/压测用：cpu-burner + HPA（可整体删除）
├── 10-hpa-maven-demo-test.yaml # 真实应用：test-app/maven-demo
└── 20-load-test-app.yaml       # 压测 Job（用完即删）
```

```bash
kubectl apply -f manifests/hpa/00-hpa-demo.yaml
kubectl apply -f manifests/hpa/10-hpa-maven-demo-test.yaml
kubectl get hpa -A
```

期望输出（`TARGETS` 一开始可能是 `<unknown>`，等 15~30s 再刷）：

```
NAMESPACE   NAME         REFERENCE               TARGETS      MINPODS   MAXPODS   REPLICAS
hpa-demo    cpu-burner   Deployment/cpu-burner   cpu: 989%/60%   1      5        1
test-app    maven-demo   Deployment/maven-demo   cpu: 2%/70%     1      3        1
```

---

## 4. HPA 配置逐字段详解

```yaml
apiVersion: autoscaling/v2            # v2 才有 behavior 和多指标；v1 只有 CPU
kind: HorizontalPodAutoscaler
metadata:
  name: maven-demo
  namespace: test-app
spec:
  scaleTargetRef:                     # 扩谁：必须是带 scale 子资源的对象
    apiVersion: apps/v1               # Deployment / StatefulSet / ReplicaSet 都行
    kind: Deployment
    name: maven-demo
  minReplicas: 1                      # 下限：缩容永远不低于它；也是"保底容量"
  maxReplicas: 3                      # 上限：扩不上去时先看这里，再看配额/节点
  metrics:
    - type: Resource                  # 指标类型：Resource / Pods / Object / External
      resource:
        name: cpu                     # cpu 或 memory
        target:
          type: Utilization           # 按"占 request 的百分比"算（最常用）
          averageUtilization: 70      # 所有目标 Pod 的 CPU 平均利用率目标 70%
  behavior:                           # 扩缩容节奏控制（v2 新增）
    scaleUp:
      stabilizationWindowSeconds: 30  # 扩容也要看窗口：30s 内取最小推荐值，避免指标毛刺立刻扩建
      selectPolicy: Max               # 多条 policy 冲突时取"扩得最多"的那条
      policies:
        - type: Pods                  # 每 30s 最多加 1 个 Pod
          value: 1
          periodSeconds: 30
    scaleDown:
      stabilizationWindowSeconds: 120 # 缩容看 120s 窗口内的最大推荐值（生产建议 300）
      policies:
        - type: Pods
          value: 1                    # 每分钟最多减 1 个
          periodSeconds: 60
```

### 4.1 三种 `target.type` 的区别（选错就白配）

| 类型 | 写法 | 适用 |
|---|---|---|
| `Utilization` | `averageUtilization: 70` | **推荐**。按 `用量 / requests.cpu` 算，和 Pod 规格解耦，最稳 |
| `AverageValue` | `averageValue: 200m` | 想让"每 Pod 吃满 200m 就扩"，但规格变了要跟着改，容易忘 |
| `Value` | `value: "10"` | 只对 Object/External 有意义，比如"每副本对应 10 个连接" |

### 4.2 计算公式（必须理解，否则永远看不懂日志）

```
desiredReplicas = ceil( currentReplicas × ( currentMetricValue / desiredMetricValue ) × (1 + tolerance) 判断 )

utilization = Σ(所有目标 Pod 的 CPU 用量) / Σ(所有目标 Pod 的 requests.cpu) × 100%
```

拿本次实测 B 举例：1 副本、`requests.cpu=50m`、实测用量 133m → 利用率 `133/50 = 266%`；
目标 70% → `ceil(1 × 266/70) = ceil(3.8) = 4` → 被 `maxReplicas: 3` 截到 **3**。事实也是 3。

### 4.3 多指标时取"最大"

```yaml
  metrics:
    - type: Resource
      resource: {name: cpu, target: {type: Utilization, averageUtilization: 70}}
    - type: Resource
      resource: {name: memory, target: {type: Utilization, averageUtilization: 80}}
```

HPA 会分别算出两个推荐副本数，**取较大的那个**。所以配了内存指标之后，谁先到线就按谁扩。

---

## 5. 实测 A：演示负载 1→5→1

### 5.1 负载与 HPA

`manifests/hpa/00-hpa-demo.yaml`：`busybox` 里 `while :; do :; done` 把单核跑满，`requests.cpu: 100m`、`limits.cpu: 1`，HPA 目标 60%、范围 1~5。

### 5.2 起负载后的观测（`kubectl -n hpa-demo get hpa -w`）

```
[12:18:06] cpu: 989%/60%   1  5  3   | 989m
[12:18:16] cpu: 989%/60%   1  5  5   | 991m 989m 989m          ← 15s 内从 1 直接到 5
[12:18:26] cpu: 989%/60%   1  5  5   | 996m 995m 993m 995m 993m
```

HPA 事件（`kubectl -n hpa-demo describe hpa cpu-burner`）把过程写得很清楚：

```
Warning  FailedGetResourceMetric   3m10s  failed to get cpu utilization: no metrics returned from resource metrics API
Normal   SuccessfulRescale         2m55s  New size: 3; reason: cpu resource utilization (percentage of request) above target
Normal   SuccessfulRescale         2m40s  New size: 5; reason: cpu resource utilization (percentage of request) above target
```

两个关键点：

1. **第一条 Warning 是正常的**：Pod 刚创建，metrics-server 还没采到数，HPA 先报"拿不到指标"，30s 后自己恢复。看到这条不用改配置。
2. **1→3→5 是 `behavior` 在起作用**：`scaleUp` 配了"每 15s 最多 +2 个"，所以是 1→3→5，而不是一步到 5。

### 5.3 缩容（把 workload 改成 `sleep`）

```
[12:20:49] cpu: 991%/60%  5  ← patch 生效，新 Pod 起来
[12:21:20] cpu: 0%/60%    5
[12:21:50] cpu: 0%/60%    2  ← 60s 稳定窗口到期，5→2（每次最多减一半）
[12:22:51] cpu: 0%/60%    1  ← 再减到 minReplicas
```

事件：`New size: 2; reason: All metrics below target` / `New size: 1; reason: All metrics below target`。

**为什么是 5→2 而不是 5→4**：`scaleDown.policies` 里 `Percent: 50 / 60s`，一次最多减当前的一半（5×50%=2.5，向下取整到 2）。

---

## 6. 实测 B：真实应用 `test-app/maven-demo`

### 6.1 为什么选它、为什么 request 要改

`test-app/maven-demo` 是 Java 应用，带 Istio sidecar（Pod 显示 `2/2`），原资源配置 `requests.cpu: 50m / limits.cpu: 500m`。

`requests.cpu: 50m` 对 JVM 来说太小：空闲 1m 就已经是 2% 利用率，任何一点请求都会把百分比顶到几百，HPA 会"一有流量就冲到 max"。本次为了验证机制没有改 request（保持现场原样），但**生产上线前必须把 request 调到真实水位**（本应用压测单副本 90~130m，建议 `requests.cpu: 200m`，目标 70% → 约 140m 触发）。

### 6.2 压测方式

`manifests/hpa/20-load-test-app.yaml`：8 个 busybox Pod 并发 `wget` 打 `http://maven-demo.test-app.svc.cluster.local:8080/api/hello`，跑 200 秒。

```bash
kubectl apply -f manifests/hpa/20-load-test-app.yaml
kubectl -n test-app get hpa maven-demo -w
```

### 6.3 第一次：HPA 算了 3 个，但 Pod 起不来（真实踩坑）

```
[12:26:09] maven-demo  cpu: 266%/70%  1  3  1   | pod-cpu: 133m
[12:26:40] maven-demo  cpu: 186%/70%  1  3  2   | 但 ready/total 一直是 1/1
[12:27:10] maven-demo  cpu: 176%/70%  1  3  3   | 仍然只有 1 个 Pod
```

`kubectl -n test-app describe deploy maven-demo` 给出原因：

```
Type: ReplicaFailure  Status: True
Message: pods "maven-demo-..." is forbidden: exceeded quota: env-quota,
         requested: limits.cpu=1500m, used: limits.cpu=2900m, limited: limits.cpu=4
```

**HPA 只改副本数，不管能不能创建。** 命名空间配额 `env-quota` 的 `limits.cpu` 只有 4 核，当时已用 2900m，新建 3 个 Pod（3×500m=1500m）直接超限 → ReplicaSet 反复重试，HPA 却一直显示"3 副本"（因为 `currentReplicas` 读的是 spec）。

### 6.4 修法：把配额放开到能容纳 maxReplicas

先把账算清楚：`maxReplicas × limits.cpu = 3 × 500m = 1500m`，再留出压测 Job 与其他组件的余量，把 test-app 的 `limits.cpu` 从 4 提到 8、`requests.cpu` 从 2 提到 4：

```bash
kubectl -n test-app patch resourcequota env-quota --type merge -p \
 '{"spec":{"hard":{"requests.cpu":"4","requests.memory":"4Gi","limits.cpu":"8","limits.memory":"8Gi"}}}'
```

（仓库里 `manifests/argocd/00-namespaces.yaml` 已同步这一处，避免下次重装回退。）

### 6.5 第二次：副本落地，负载被摊薄

```
[12:30:30] cpu: 2%/70%    3/3   | 3m 1m 3m      ← 之前被卡的 2 个 Pod 立刻补上
[12:31:00] cpu: 5%/70%    3/3   | 103m 29m 81m  ← 压测开始
[12:31:16] cpu: 85%/70%   3/3   | 57m 29m 53m
[12:32:47] cpu: 38%/70%   3/3   | 35m 7m 37m
[12:33:48] cpu: 41%/70%   3/3   | 65m 16m 57m
```

这就是 HPA 的价值：**同样的流量，从 1 个 Pod 扛 266%，变成 3 个 Pod 各扛 27~41%**，回到了目标线以下，所以停在 3（max）不再动。

### 6.6 撤压后自动缩回

```
[12:34:19] cpu: 17%/70%  3
[12:36:19] cpu: 2%/70%   2   ← 缩容
[12:37:20] cpu: 2%/70%   1   ← 回到 minReplicas
```

事件（`kubectl -n test-app describe hpa maven-demo`）完整时间线：

```
Normal  SuccessfulRescale  11m   New size: 2; reason: cpu resource utilization (percentage of request) above target
Normal  SuccessfulRescale  10m   New size: 3; reason: cpu resource utilization (percentage of request) above target
Normal  SuccessfulRescale  112s  New size: 2; reason: All metrics below target
Normal  SuccessfulRescale  52s   New size: 1; reason: All metrics below target
```

---

## 7. 日常使用手册

### 7.1 看状态

```bash
kubectl get hpa -A                          # 全局：当前/目标利用率、副本区间、现副本
kubectl -n test-app describe hpa maven-demo # 事件 + Conditions（排障第一入口）
kubectl -n test-app get hpa maven-demo -o yaml | sed -n '/status:/,$p'
kubectl -n test-app top pod -l app=maven-demo   # 实际用量，和 HPA 算的百分比对照
```

`describe` 里三个 Condition 的含义：

| Condition | True 表示 | 常见非 True 原因 |
|---|---|---|
| `AbleToScale` | 能正常读写 scale 子资源 | `FailedGetScale`（target 写错/被删） |
| `ScalingActive` | 能取到指标并算出建议值 | `FailedGetResourceMetric`（metrics 没数）、`missing request for cpu` |
| `ScalingLimited` | 建议值被 min/max 截断（**True 是正常的**） | — |

### 7.2 临时停用 / 固定副本

```bash
# 方式一：把上下限设成同一个数（最安全，随时改回来）
kubectl -n test-app patch hpa maven-demo --type merge -p '{"spec":{"minReplicas":2,"maxReplicas":2}}'
# 恢复
kubectl -n test-app patch hpa maven-demo --type merge -p '{"spec":{"minReplicas":1,"maxReplicas":3}}'

# 方式二：直接删 HPA（Deployment 保留当前副本数不再变）
kubectl -n test-app delete hpa maven-demo
```

**不要用 `kubectl scale deploy` 手动压副本**：HPA 15s 内会按指标改回去，看起来像"手改了没生效"。

### 7.3 改阈值 / 改范围

```bash
kubectl -n test-app patch hpa maven-demo --type merge \
  -p '{"spec":{"metrics":[{"type":"Resource","resource":{"name":"cpu","target":{"type":"Utilization","averageUtilization":60}}}]}}'
```

### 7.4 在 Grafana 里看（kube-state-metrics 已有指标）

Prometheus 现成可用的 4 个指标：`kube_horizontalpodautoscaler_status_current_replicas`、`..._status_desired_replicas`、`..._spec_max_replicas`、`..._spec_target_metric`。

```promql
# 当前副本 vs 期望副本（两条线贴合说明已稳定，分离说明正在扩缩）
kube_horizontalpodautoscaler_status_current_replicas{namespace="test-app"}
kube_horizontalpodautoscaler_status_desired_replicas{namespace="test-app"}

# 谁顶在 max 上（长期 =1 说明容量不够或 request 设小了）
kube_horizontalpodautoscaler_status_current_replicas
  == on(namespace, horizontalpodautoscaler) kube_horizontalpodautoscaler_spec_max_replicas
```

### 7.5 清理演示环境

```bash
kubectl delete -f manifests/hpa/00-hpa-demo.yaml   # 删命名空间 hpa-demo（含 CPU 打满的演示 Pod）
kubectl -n test-app delete job load-maven-demo --ignore-not-found
```

---

## 8. 排错速查

| 现象 | 真实原因 | 怎么确认 | 怎么修 |
|---|---|---|---|
| `TARGETS` 一直是 `<unknown>` | ① Pod 刚起没采集到 ② metrics-server 挂了 ③ 容器没写 `requests.cpu` | `kubectl top pod`；`describe hpa` 看 Warning | 等 30s；修 metrics-server；补 requests |
| 事件 `missing request for cpu` | 容器缺 `resources.requests.cpu` | `kubectl get deploy -o jsonpath='{...resources}'` | 补 requests（Utilization 模式必须） |
| 事件 `failed to get cpu utilization: did not receive metrics for targeted pods (pods might be unready)` | 新 Pod 还没 Ready（探针没过/正在拉镜像） | `kubectl get pod`、`describe pod` 看 Events | 修探针/镜像；这是扩容过程中的正常告警 |
| 副本数上去了但 Pod 起不来 | 配额不足 / 节点资源不足 / PVC 绑定失败 | `describe deploy` 看 `ReplicaFailure`；`get pod` 看 `Pending` | 放配额；加节点或降 request；查 PVC |
| 一直顶在 `maxReplicas` 不降 | request 设太小（利用率长期虚高）或真流量大 | `kubectl top pod` 与 request 对比 | 调 request 到真实水位；提高 max |
| 负载没了也不缩容 | 默认 5 分钟稳定窗口 | `describe hpa` 看 `ScaleDownStabilized` | 正常行为；要快就调 `behavior.scaleDown` |
| 副本数来回跳 | 指标在阈值附近抖动 + 稳定窗口太短 | 看 Grafana 利用率曲线是否贴着目标线 | 加大 `stabilizationWindowSeconds`；把目标设成 60~70 而不是贴着均值 |
| 手改副本 15s 后被改回 | HPA 在管 | `get hpa` 存在 | 想固定就改 min=max |
| ArgoCD 同步后副本被打回 1 | GitOps 声明的 `replicas: 1` 与 HPA 冲突 | ArgoCD UI 显示 Deployment OutOfSync | App 加 `ignoreDifferences: /spec/replicas` + `RespectIgnoreDifferences=true` |

---

## 9. 坑与最佳实践

1. **`requests.cpu` 是 HPA 的地基。** 它既是"百分比的分母"，也是调度的依据。设小了 → 利用率虚高、常年顶 max（本例 test-app 50m 就是反面教材）；设大了 → 永远扩不动、白占调度额度。**取值办法**：压测单副本稳态用量 × 1.2~1.5。
2. **`limits.cpu` 会封顶单 Pod 用量。** `limits.cpu: 500m` 时单 Pod 最多 500m，利用率上限 = 500/request。如果 request 也是 500m，那这个 Pod 永远不可能超过 100%，HPA 就废了 —— 这是"配了 HPA 却从不扩容"的最隐蔽原因。
3. **配额和 HPA 必须一起算。** `maxReplicas × limits.cpu ≤ 命名空间 limits.cpu 余量`，`maxReplicas × requests.cpu ≤ requests.cpu 余量`。本次实测就是被 `limits.cpu=4` 卡住的。
4. **单节点集群的 `maxReplicas` 要按节点余量设。** 本机 16 核，当前已用约 0.8 核；`maxReplicas` 过大只会换来一堆 `Pending`。多节点时配合 cluster-autoscaler 才有意义。
5. **内存指标慎用于 JVM。** JVM 堆涨上去不会立刻还，内存利用率只增不减，HPA 会单向扩到 max。Java 应用优先用 CPU，或用 Prometheus Adapter 接 QPS/队列长度这类业务指标。
6. **HPA 与 VPA 不要同时管同一个资源**（一个要改副本、一个要改 request，会打架）。
7. **发布期与 HPA。** 滚动更新时新旧 ReplicaSet 交替，HPA 按所有 Pod 平均算，`minReplicas` 决定发布期最低容量；生产建议 `minReplicas ≥ 2` + 配 PDB，避免单副本抖动。
8. **Istio sidecar 也算 Pod 资源。** 注入后 Pod 是 `2/2`，sidecar 的 CPU 计入 Pod 用量但 request 通常很小，会让利用率偏高——按"app + sidecar 的 request 之和"来定目标更准。
9. **GitOps 冲突（本集群将来一定会遇到）**：`maven-helm-test` 这类 ArgoCD 应用 `selfHeal=true`，Helm chart 里写死 `replicas: 1` 时，HPA 扩到 3 会被同步回 1。两个解法任选：① chart 里删掉 `replicas` 字段；② Application 加：

   ```yaml
   spec:
     ignoreDifferences:
       - group: apps
         kind: Deployment
         jsonPointers: ["/spec/replicas"]
     syncPolicy:
       syncOptions: ["RespectIgnoreDifferences=true"]
   ```

10. **不要给"有状态单实例"配 HPA**（MySQL、Redis 主库、单副本中间件），它们扩副本不解决瓶颈，还容易脑裂。

---

## 10. 上线检查清单（照着勾）

- [ ] `kubectl top pod` 有数，`apiservice v1beta1.metrics.k8s.io` 是 `Available=True`
- [ ] 目标容器有 `resources.requests.cpu`，且数值接近真实稳态用量
- [ ] `limits.cpu / requests.cpu` 的比值 ≥ 2（否则利用率天花板太低）
- [ ] `maxReplicas × limits.cpu` 不超过命名空间配额余量与节点余量
- [ ] `minReplicas ≥ 2`（生产）、配了 PDB
- [ ] `behavior.scaleDown.stabilizationWindowSeconds ≥ 300`（生产）
- [ ] 有就绪探针（否则新 Pod 立刻接流量，扩容等于没扩）
- [ ] GitOps/Helm 不再写死 `replicas`
- [ ] Grafana 有 HPA 副本数曲线与告警（顶 max 超过 10 分钟告警）

---

## 11. 本次留下的文件

| 路径 | 作用 |
|---|---|
| `manifests/hpa/00-hpa-demo.yaml` | 演示/压测环境（namespace `hpa-demo` + busybox 打满 CPU + HPA 1~5） |
| `manifests/hpa/10-hpa-maven-demo-test.yaml` | 真实应用 HPA（`test-app/maven-demo`，1~3，目标 70%） |
| `manifests/hpa/20-load-test-app.yaml` | 压测 Job（8 并发 wget，200s，用完即删） |
| `manifests/argocd/00-namespaces.yaml` | test-app 配额由 4 核提到 8 核（HPA 扩容所需） |
| `scripts/hpa/01-watch-scaleup.sh` | 观察扩容（每 10s 打一次 HPA/副本/CPU） |
| `scripts/hpa/02-watch-scaledown.sh` | 把负载改空闲并观察缩容 |
| `scripts/hpa/03-watch-app-scaleup.sh` | 业务应用压测 + 观察 |
| `scripts/hpa/04-quota-and-retest.sh` | 放开配额后重跑压测（含配额 patch） |
| `scripts/hpa/05-scaledown-and-events.sh` | 撤压、观察缩容、导出两套 HPA 事件 |

现状：`hpa-demo/cpu-burner` 已回到空闲 1 副本；`test-app/maven-demo` 已缩回 1 副本、HPA 保留（`cpu: 2%/70%`）。