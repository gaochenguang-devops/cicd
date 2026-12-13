---
title: Rancher 回退
service: rancher
type: rollback
env: [all]
version: v2.13.3
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/rancher/
  - scripts/rancher/
---

# Rancher 回退

> 本环境 Rancher：Helm 部署，release `rancher`（chart `rancher-2.13.3`），命名空间 `cattle-system`，
> 镜像 `rancher/rancher:v2.13.3`；配套 `rancher-webhook`（chart `108.0.3+up0.9.3`）。
>
> **官方明确说明：Rancher 不支持降级。** 升级时它会把自身状态（CRD、Secret、下游集群的
> cluster agent 版本）推进到新版本，回退二进制会读到不认识的数据结构。
> 所以本文的回退分两档：**chart 参数回退**（轻）和 **etcd 快照恢复**（重，等于回滚整个集群）。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 影响 |
|---|---|---|---|
| 改了 chart 参数（副本/资源/Ingress）导致异常 | 3.1 A：`helm rollback` | 5 min | 仅 Rancher 重启 |
| 升级失败但 Pod 未起来、数据未迁移 | 3.1 A + 3.2 A | 10 min | Rancher 不可用期间下游集群失去管理面 |
| 升级成功但 UI / 集群管理异常 | 3.2 B：etcd 快照恢复 | 40 min+ | **整个 K8s 回滚到快照点** |
| 汉化/代理容器坏了 | 3.3 | 3 min | 无 |

**判断顺序**：先看 `helm history` 与 Pod 状态，再决定是"回 chart"还是"回 etcd"。
etcd 恢复是不可逆的重操作，必须最后才用。

## 2. 回退前快照

Rancher 升级前，**必须同时做三份备份**：

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /root/backup/rancher-$TS

# 1) Helm 发布快照（含 values，可据此回滚）
helm -n cattle-system get values rancher  > /root/backup/rancher-$TS/values.yaml
helm -n cattle-system get manifest rancher > /root/backup/rancher-$TS/manifest.yaml

# 2) Rancher 自身 CRD 与 Secret（轻量恢复用）
kubectl get crd -l 'helm.sh/chart=rancher-2.13.3' -o yaml > /root/backup/rancher-$TS/crds.yaml
kubectl -n cattle-system get secret,cm -o yaml > /root/backup/rancher-$TS/config.yaml
kubectl -n cattle-system get deploy,sts -o yaml > /root/backup/rancher-$TS/workloads.yaml

# 3) etcd 快照（重恢复的唯一依据）
#    单节点 kubeadm 集群，etcd 是 kube-system 下的静态 Pod
kubectl -n kube-system get pod -l component=etcd -o name
kubectl -n kube-system exec etcd-pxe-boot-test-1 -- \
  etcdctl --cacert=/etc/kubernetes/pki/etcd/ca.crt \
          --cert=/etc/kubernetes/pki/etcd/server.crt \
          --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /var/lib/etcd/snapshot-$TS.db

kubectl -n kube-system exec etcd-pxe-boot-test-1 -- \
  etcdctl --cacert=/etc/kubernetes/pki/etcd/ca.crt \
          --cert=/etc/kubernetes/pki/etcd/server.crt \
          --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot status /var/lib/etcd/snapshot-$TS.db -w table

# 4) 把快照拷到宿主机之外（cluster 挂了也能取）
cp /var/lib/etcd/snapshot-$TS.db /root/backup/rancher-$TS/
```

判据：`snapshot status` 显示 `hash` 与 `totalKey` 正常，文件大小 > 10 MB。

## 3. 回退步骤

### 3.1 应用层回退（chart 级）

**A. `helm rollback`**

```bash
helm -n cattle-system history rancher
helm -n cattle-system rollback rancher 0          # 回到 revision 0 之前的上一版
kubectl -n cattle-system rollout status deploy/rancher --timeout=600s
```

`rancher-webhook` 要一起回，否则 API 版本协商会失败：

```bash
helm -n cattle-system history rancher-webhook
helm -n cattle-system rollback rancher-webhook
```

**B. 显式回镜像（chart 已被覆盖、或无 history）**

```bash
helm -n cattle-system upgrade rancher rancher-stable/rancher \
  --version 2.13.3 \
  --set image.tag=v2.13.3 \
  --reuse-values
```

> 注意：这只是"重装同一版本"，不是真正降级。若升级已完成数据迁移，这一步无效，直接看 3.2 B。

### 3.2 数据层回退

**A. 轻量恢复（Rancher 自己的 CRD/Secret）**

仅适用于"升级把 Rancher 的配置写坏了、但集群本身健康"：

```bash
kubectl apply -f /root/backup/rancher-$TS/crds.yaml
kubectl apply -f /root/backup/rancher-$TS/config.yaml

kubectl -n cattle-system rollout restart deploy/rancher
kubectl -n cattle-system rollout status deploy/rancher --timeout=600s
```

**B. etcd 快照恢复（重操作，整个集群回滚）**

⚠️ 这一步会**把整个 K8s 回到快照时间点**：快照之后创建的所有资源（不止 Rancher）都会消失。
执行前必须确认：

- 快照时间点之后没有重要业务变更（GitOps 仓库里的清单可以重放，PVC 数据不会回滚）
- 已通知所有使用方
- 有物理/控制台访问能力（恢复过程 kube-apiserver 不可用）

```bash
# 1) 停控制面：把静态 Pod 的 manifest 移走
mv /etc/kubernetes/manifests/kube-apiserver.yaml   /root/
mv /etc/kubernetes/manifests/kube-controller-manager.yaml /root/
mv /etc/kubernetes/manifests/kube-scheduler.yaml   /root/
mv /etc/kubernetes/manifests/etcd.yaml             /root/

# 2) 用快照恢复数据目录
etcdctl snapshot restore /root/backup/rancher-$TS/snapshot-$TS.db \
  --data-dir=/var/lib/etcd-restore

# 3) 替换数据目录（先备份现有）
mv /var/lib/etcd /var/lib/etcd.broken-$(date +%s)
mv /var/lib/etcd-restore /var/lib/etcd

# 4) 放回控制面 manifest，etcd 会以恢复后的数据启动
mv /root/etcd.yaml                    /etc/kubernetes/manifests/
mv /root/kube-apiserver.yaml          /etc/kubernetes/manifests/
mv /root/kube-controller-manager.yaml /etc/kubernetes/manifests/
mv /root/kube-scheduler.yaml          /etc/kubernetes/manifests/

# 5) 等 API 回来
sleep 60
kubectl get nodes
kubectl -n cattle-system get pod
```

判据：`kubectl get nodes` 返回 `Ready`；Rancher Pod 起来后能登录，且下游集群列表与快照点一致。

### 3.3 配置回退

```bash
cd /root/cicd && git log --oneline -5 -- manifests/rancher/
git checkout <上个好提交> -- manifests/rancher/
kubectl apply -f manifests/rancher/

# 汉化侧：rancher-zh 的 nginx 代理/静态资源
kubectl -n cattle-system get deploy | grep -i zh
kubectl -n cattle-system rollout restart deploy/rancher-zh-proxy 2>/dev/null || true
```

汉化常见问题：`rancher-zh-proxy` 的 upstream 指向 Rancher Service 名，改名后会 502。

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| Pod 就绪 | `kubectl -n cattle-system get pod` | rancher、rancher-webhook Running |
| Helm 状态 | `helm -n cattle-system list` | STATUS 为 `deployed` |
| 版本 | Rancher UI 左下角 / `https://rancher.corp.local/v3/settings/server-version` | 与目标版本一致 |
| 登录 | 浏览器 + `admin` 账号 | 能进 |
| 下游集群 | Cluster Management | 集群列表完整，状态 Active |
| 集群可操作 | 进入 local 集群 → Nodes | 能看到节点，无 401 |
| Webhook 正常 | `kubectl -n cattle-system logs deploy/rancher-webhook --tail=50` | 无 TLS/证书错误 |
| CRD 完整 | `kubectl get crd \| grep cattle.io \| wc -l` | 与快照条数一致 |

## 5. 不可逆点（必读）

1. **Rancher 官方不支持降级。** 一旦升级流程跑完（含 DB 迁移与下游 cluster agent 升级），回退旧版本会导致 Rancher 无法启动或下游集群失联。唯一的"回退"是 etcd 恢复。
2. **etcd 恢复会回滚整个集群。** 快照点之后的 Namespace、Deployment、ConfigMap 全部消失；PVC 里的数据不会回滚，可能造成"资源没了但数据还在"的不一致。
3. **下游 cluster agent 版本不会自动降。** Rancher 升级时会推动下游 agent 升级，即使控制面回退，agent 已升级的集群仍可能与旧 Rancher 不兼容。
4. **`rancher-webhook` 版本锁。** 它与 Rancher 主版本强绑定，单独升级/回退任一个都会导致 admission 失败。

## 6. 回退后必须做的事

- 在 `../02-install/Rancher部署与汉化.md` 补「回退记录」，注明是 chart 回退还是 etcd 恢复
- etcd 恢复后，重新 `kubectl apply` 一遍 `manifests/` 下所有清单（ArgoCD 也会自动补齐）
- 检查 ArgoCD 是否因集群回滚出现 `OutOfSync`，必要时手动 sync
- 把「升级前必须做 etcd 快照」写成硬性前置条件，贴在升级文档开头
- 24 小时内重做一次 etcd 快照，确认备份链路可用
