---
title: storage 是什么
service: storage
type: guide
env: [dev, test, prod]
version: 1.12.2
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/infra/
---

# storage 是什么

## 1. 一句话

**集群的磁盘供给层**，主体是 Longhorn——它把节点上的磁盘切出一块，做成可以按需分配（PVC）、能打快照的卷给 Pod 用。

本环境同时存在**两种存储**，用哪个取决于清单里写的 StorageClass：

| StorageClass | 谁提供 | 数据在哪 | 能快照吗 |
|---|---|---|---|
| `longhorn` | Longhorn v1.12.2 | `/var/lib/longhorn`（块设备文件） | 能 |
| `local` / `local-*` | 手工创建的 PV，绑宿主目录 | 宿主机的具体路径（如 `/data/harbor`） | 不能 |

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| Pod 重启后数据还在（PVC 绑定不变） | 节点磁盘坏掉后的数据安全（单节点 + 单副本） |
| 按需分配、在线扩容 | 跨节点高可用（只有一台机器） |
| 卷快照（升级前留退路） | 异地容灾（快照也在同一块盘上） |
| 统一的容量视图（Longhorn UI） | 高性能（Longhorn 是网络块存储，比本地盘慢一档） |

## 3. 在你这套环境里长什么样

| 项 | 值 |
|---|---|
| 版本 | Longhorn v1.12.2（Helm chart `longhorn-108.4.1+up1.12.2`） |
| 命名空间 | `longhorn-system` |
| 入口 | `https://longhorn.corp.local`（经 ingress-nginx，LoadBalancer `192.168.200.201`） |
| 数据目录 | `/var/lib/longhorn`（在根盘或数据盘上，见 UI 的 Node 页） |
| 默认副本数 | 1（单节点只能是 1） |

当前吃掉存储的主要卷：

| PVC | 大小 | 产品 | 说明 |
|---|---|---|---|
| `data-elasticsearch-0` | 10Gi | ELK | 日志索引，Longhorn |
| `jaeger-badger` | 5Gi | Jaeger | 链路数据，Longhorn |
| `loki-data` | 10Gi | （已停用） | Loki 副本为 0，卷仍占着 |
| `harbor-registry-pvc` | 30Gi | Harbor | 镜像层，`local` |
| `harbor-database-pvc` | 5Gi | Harbor | PG，`local` |
| `jenkins-home` | 10Gi | Jenkins | hostPath `/data/jenkins` |
| `openproject-pg` / `openproject-assets` | 5Gi / 4Gi | OpenProject | `local` |
| `sonar-data` / `sonar-pg` / `sonar-plugins` | 10/5/1 Gi | Sonar | `local` |
| `artifactory-data` / `artifactory-pg` | 20Gi / 5Gi | Artifactory | `local` |
| `keycloak-pg` | 5Gi | Keycloak | `local` |
| `nexus-data` | 10Gi | Nexus | `local-nexus` |

## 4. 必须知道的 4 个概念

**StorageClass**：PVC 申请时指定「要哪一类的盘」。写 `longhorn` 就是 Longhorn 动态供给；写 `local` 是提前建好的静态 PV，只能绑一次。

**副本（replica）**：Longhorn 把每个卷复制几份。单节点只能 1 份，所以**卷的可用性等于磁盘的可用性**，没有冗余。

**快照（snapshot）**：卷在某一刻的只读副本，存在同一块盘上。能防「误删文件」，不防「盘坏」。

**Reclaim Policy（回收策略）**：删 PVC 后 PV 怎么处理。`Delete` 会连数据一起删，`Retain` 保留。本环境两种都有，**删 PVC 前务必先看策略**：

```bash
kubectl get pv <pv名> -o jsonpath='{.spec.persistentVolumeReclaimPolicy}'
```

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| 所有有状态产品 | ES / Jaeger / Harbor / Jenkins / PG 全家都依赖它 |
| backup | 卷快照是 ELK、Jaeger 唯一的备份手段 |
| Kubernetes | PVC 绑定不上，Pod 就永远 `Pending` / `ContainerCreating` |
| iscsid | Longhorn 用 iSCSI，`systemctl status iscsid` 必须是 active |

## 6. 从哪进去

浏览器：`https://longhorn.corp.local`

登录：Longhorn 自身**没有账号体系**，认证由 gateway 的 Basic Auth 提供——用户名 `monitoring`，密码见 `.env` 的 `GATEWAY_BASIC_PASS`。

> 如果你打开是 401 弹窗，输的就是上面这组；如果直接进去了，说明网关那层的 auth 被关掉了。

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| Pod 卡 `ContainerCreating`，Events 报 `FailedMount` | Longhorn 卷异常：UI 的 Volume 页看是否 `Degraded`/`Faulted` |
| 节点 `DiskPressure` | 根盘或数据盘满了，见 [`06-runbook/磁盘容量治理.md`](../06-runbook/磁盘容量治理.md) |
| 卷 `Degraded` | 副本所在磁盘有问题，单副本下等于卷不可用 |
| 扩容后 Pod 里 `df` 没变 | 只扩了 PVC，文件系统没扩，需要进 Pod `resize2fs` / `xfs_growfs` |
| Longhorn UI 打不开 | 先按 `network` 的五步定位，再看 `longhorn-system` 的 Pod |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么建卷、扩容、打快照 | [`03-usage/storage-使用手册.md`](../03-usage/storage-使用手册.md) |
| 磁盘满了怎么清 | [`06-runbook/磁盘容量治理.md`](../06-runbook/磁盘容量治理.md) |
| 换盘 / 迁移容器存储 | [`06-runbook/节点磁盘扩容与容器存储迁移.md`](../06-runbook/节点磁盘扩容与容器存储迁移.md) |
