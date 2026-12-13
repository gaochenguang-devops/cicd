---
title: Kubernetes 是什么
service: kubernetes
type: guide
env: [dev, test, prod]
version: 1.32.13
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/infra/
---

# Kubernetes 是什么

## 1. 一句话

**一台机器上跑着的一整套容器编排系统**：你把「要跑什么容器、要几个、怎么暴露」写成 YAML 交给它，它负责把容器真正跑起来、挂了重启、扩缩容。

本环境的特殊性：**只有一个节点**，所以它的高可用能力（多副本调度、故障迁移）在这里基本用不上，它实际承担的是「统一的部署接口 + 统一的日志/指标采集点」。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 20+ 个组件的统一部署方式（都写 YAML） | 节点宕机后自动迁移（只有一个节点，无处可迁） |
| 容器挂了自动重启、探针失败自动摘流量 | 数据持久化的高可用（Longhorn 单副本，盘坏即丢） |
| 服务发现与内部 DNS（`*.svc.cluster.local`） | 对外暴露（要走 gateway 反代） |
| 资源配额与限制（requests/limits） | 真正的多租户隔离（单集群、集群管理员权限） |

## 3. 在你这套环境里长什么样

```
pxe-boot-test-1   v1.32.13   Rocky Linux 10.2   16C / 35G   containerd 2.4.2
  ├── control-plane 组件（静态 Pod，/etc/kubernetes/manifests/）
  │     kube-apiserver / kube-controller-manager / kube-scheduler / etcd
  ├── kubelet + containerd（systemd 服务）
  └── 26 个业务命名空间（argocd / jenkins / harbor / elk / monitoring …）
```

| 组件 | 版本 | 作用 |
|---|---|---|
| kube-apiserver | v1.32.13 | 所有操作的唯一入口，`kubectl` 就是在跟它说话 |
| etcd | 3.5.x | 集群全部状态的数据库（**唯一不能丢的东西**） |
| containerd | 2.4.2 | 真正拉镜像、起容器的运行时 |
| Calico | v3.32.3 | Pod 网络（每个 Pod 一个 IP，跨节点互通；单节点下只管本机） |
| CoreDNS | v1.11.3 | 集群内域名解析，额外加了 `*.corp.local` 的 hosts 记录 |
| metrics-server | v0.7.2 | 提供 `kubectl top`，HPA 取指标也靠它 |

## 4. 必须知道的 5 个概念

**Namespace（命名空间）**：给资源分组的前缀。`kubectl -n jenkins get pod` 里的 `-n jenkins` 就是它。本环境几乎每个产品一个 namespace，**忘了 `-n` 是最常见的「查不到东西」原因**。

**Pod**：最小运行单位，一个或多个容器的集合。你看到的 `1/1 Running` 就是 Pod。

**Deployment / StatefulSet**：管 Pod 的两种方式。无状态的用 Deployment（挂了自己重建），有存储或固定身份的用 StatefulSet（如 `data-elasticsearch-0` 这种带序号的 Pod）。

**Service**：给一组 Pod 一个固定虚拟 IP。Pod 重建后 IP 会变，Service 的 ClusterIP 不变，所以内部调用都走 Service 名。

**PVC / PV**：存储申请与存储实体。PVC 是「我要 10G」，PV 是「实际给你的一块盘」。本环境有两种来源：Longhorn（分布式块存储）和 `local`（直接绑宿主目录）。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| 所有产品 | 全部跑在它上面，没有它什么都起不来 |
| Longhorn | 提供 PVC 的存储层，它挂了所有用 Longhorn 的 Pod 都会卡在 `ContainerCreating` |
| MetalLB | 提供 LoadBalancer 类型的 VIP（`192.168.200.201`） |
| Prometheus | 抓 kubelet / kube-state-metrics / apiserver 指标 |
| Filebeat | 以 DaemonSet 方式挂在每个节点上收 `/var/log/pods` |
| backup | etcd 快照是唯一能把整个集群恢复的手段 |

## 6. 从哪进去

没有 Web UI（Rancher 是另一套东西，见 `50-业务与组件/rancher/`）。入口就是命令行：

```bash
ssh root@192.168.200.12
kubectl get nodes
kubectl get ns
```

API 地址：`https://192.168.200.12:6443`，管理凭据在 `/etc/kubernetes/admin.conf`（root 直接可用）。

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| `kubectl` 报 `connection refused` | apiserver / etcd 挂了：`crictl ps \| grep -E 'apiserver\|etcd'` |
| Pod 一直 `ContainerCreating` | 存储或网络：`kubectl describe pod` 看 Events 里的 `FailedMount` / `FailedCreatePodSandBox` |
| Pod `ImagePullBackOff` | 镜像地址不对或 Harbor 拉不到，见 `30-交付流水线/harbor/` |
| 节点 `NotReady` | kubelet 或 containerd 挂了：`systemctl status kubelet containerd` |
| 磁盘 `DiskPressure` | 见 [`06-runbook/环境体检与容量基线.md`](../06-runbook/环境体检与容量基线.md) |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 每天怎么用、常用命令 | [`03-usage/kubernetes-使用手册.md`](../03-usage/kubernetes-使用手册.md) |
| 环境体检、容量基线 | [`06-runbook/环境体检与容量基线.md`](../06-runbook/环境体检与容量基线.md) |
| 环境体检、容量基线 | [`06-runbook/环境体检与容量基线.md`](../06-runbook/环境体检与容量基线.md) |
| HPA 怎么配 | [`07-config/HPA自动扩缩容.md`](../07-config/HPA自动扩缩容.md) |
