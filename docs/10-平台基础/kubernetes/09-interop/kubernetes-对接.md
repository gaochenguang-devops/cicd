---
title: kubernetes 对接
service: kubernetes
type: interop
env: [all]
version: 1.32.13
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/
---

# kubernetes 对接

## 1 我在链路里的位置

**L1 集群底座，所有产品的公共地基。** 我不连任何人，所有人连我。

```
             ┌── kubectl（人）
             ├── rancher（管集群 UI）
             ├── argocd（sync 应用）
kube-apiserver 6443 ── ├── jenkins（部署/查状态）
             ├── longhorn（CSI 建卷）
             ├── metallb / calico / coredns（控制面自身）
             └── prometheus（抓 443）
kubelet 10250 ──── prometheus（node / cAdvisor 指标）
metrics-server ─── HPA（副本数决策）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 下游 | 全部产品 | HTTPS 6443 | 都要 kubeconfig |
| 下游 | prometheus | 10250 /metrics、10250 /metrics/cadvisor | 直接打节点 IP |
| 下游 | prometheus | 443（kubernetes.default） | apiserver 指标 |
| 下游 | prometheus | 9153（kube-dns） | CoreDNS 指标 |
| 下游 | HPA | metrics.k8s.io | 由 metrics-server 提供 |
| 上游 | 无 | — | 最底层 |

## 3 对接细节

| 对端 | 地址 | 认证 | 配置在哪 | 断了会怎样 |
|---|---|---|---|---|
| kubectl / 运维 | `https://192.168.200.12:6443` | `/etc/rancher/rke2/rke2.yaml`（client cert） | 本机 `~/.kube/config` | 什么都干不了 |
| Rancher | 集群内 Service | ServiceAccount token（import 时生成） | Rancher → Cluster → kubeconfig | Rancher 里集群变 `Unavailable` |
| ArgoCD | `https://kubernetes.default.svc` | SA `argocd-application-controller` | argocd 内置 | 应用 `Unknown`，不同步 |
| Jenkins | 同上 | SA / kubeconfig 凭据 | Jenkins Credentials | 部署阶段红、`Forbidden` |
| Longhorn | CSI 调用 | SA | longhorn-manager | PVC `Pending` |
| Prometheus | `192.168.200.12:10250` | SA token + CA | `prometheus-config` 的 `kubelet` job | 节点类指标消失 |
| HPA | `metrics.k8s.io` | SA | 自动 | HPA 报 `unable to get metrics` |

**为什么 kubelet 要单独配 token**：kubelet 的 10250 默认开 `webhook` 授权，匿名访问直接 401；`prometheus-config` 里必须带 `bearer_token_file` + `ca_file`，否则 job 永远 DOWN 且报 `server returned HTTP status 401`。

## 4 关键配置

```yaml
# prometheus-config 里抓 kubelet 的正确写法（缺 token 就 401）
- job_name: kubelet
  scheme: https
  bearer_token_file: /var/run/secrets/kubernetes.io/serviceaccount/token
  tls_config:
    ca_file: /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
    insecure_skip_verify: true
  static_configs:
    - targets: ['192.168.200.12:10250']
```

## 5 自检

```bash
# ① 控制面活着
kubectl get --raw='/readyz?verbose' | tail -3
# 看到什么算成功：全部 [z] 打勾，最后一行 "readyz check passed"

# ② 谁能连 API（模拟权限）
kubectl auth can-i create pods -n maven-gitops-test
# 看到什么算成功：yes

# ③ 节点与容器运行时
crictl ps --name kube-apiserver | head -2
# 看到什么算成功：一行 Running

# ④ 指标 API 可用（HPA 依赖）
kubectl top node
# 看到什么算成功：一行 CPU/MEM 数字，不是 "error: Metrics API not available"

# ⑤ CoreDNS 正常
kubectl -n kube-system get pod -l k8s-app=kube-dns -o wide
# 看到什么算成功：2/2 Running
```

## 6 相关

- [kubernetes 说明](../01-guide/kubernetes-说明.md)
- [环境体检与容量基线](../06-runbook/环境体检与容量基线.md)
- [HPA 自动扩缩容](../07-config/HPA自动扩缩容.md)
- [分层依赖与故障域（L1）](../../../70-关联与对接/interop/08-design/分层依赖与故障域.md)
- [对接矩阵](../../../70-关联与对接/interop/07-config/对接矩阵.md)
