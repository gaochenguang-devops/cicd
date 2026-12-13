---
title: storage 使用手册
service: storage
type: usage
env: [dev, test, prod]
version: 1.12.2
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/infra/
---

# storage 使用手册

> 覆盖 Longhorn UI 的全部日常操作 + 命令行等价操作。不确定点哪里时，优先用命令行——每条命令都给了「看到什么算成功」。

## 1. 开始之前

```bash
kubectl -n longhorn-system get pod | grep -v Running      # 应该只剩 Completed
kubectl get pvc -A | grep -v Bound                         # 应该为空
df -h /var/lib/longhorn 2>/dev/null || df -h /
systemctl is-active iscsid                                 # 必须 active
```

**判据**：`iscsid` active、Longhorn Pod 全 Running、没有非 Bound 的 PVC。任一不满足，先按 §6 查。

登录 UI：`https://longhorn.corp.local`，用户名 `monitoring`，密码见 `.env` 的 `GATEWAY_BASIC_PASS`。

界面只有五个菜单：**Dashboard（总览）/ Node（节点盘）/ Volume（卷）/ Backup（备份）/ Setting（设置）**。日常只用前三个。

## 2. 第一次上手：看懂这三个页面

### Dashboard

看两行数字：**Storage Available**（还能分配多少）和 **Storage Reserved**（已分配多少）。

**判据**：`Available` 低于总量的 20% 就要开始清理。本环境单盘，低于 10% 时新建 PVC 会一直 `Pending`。

### Node → 点 `pxe-boot-test-1`

看 **Disks** 表：`Path`、`Scheduled`（是否可调度）、`Space Available`。

**判据**：`Scheduled` 必须是 `true`。如果是 `false`，新建的卷不会落到这块盘上，表现是「PVC 一直 Pending 但磁盘明明有空间」。

### Volume

列出所有 Longhorn 卷，列含义：

| 列 | 含义 | 正常值 |
|---|---|---|
| State | 卷状态 | `attached`（有 Pod 在用）或 `detached` |
| Robustness | 健康度 | `healthy`；`degraded` 要查，`faulted` 等于坏了 |
| Replicas | 副本数 | 1 |
| Actual Size | 实际占用 | 远小于 Capacity 是正常的（稀疏分配） |

## 3. 日常任务

### 任务 A：新建一个卷给 Pod 用

**推荐方式：不建 PV，直接建 PVC**（动态供给会自己创建卷）。

```bash
cat <<'EOF' | kubectl apply -f -
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: demo-data
  namespace: demo
spec:
  accessModes: ["ReadWriteOnce"]
  storageClassName: longhorn
  resources:
    requests:
      storage: 2Gi
EOF
kubectl -n demo get pvc demo-data -w
```

**成功标志**：`STATUS` 从 `Pending` 变 `Bound`（约 10~30 秒）。

挂到 Pod 上：

```yaml
volumes:
- name: data
  persistentVolumeClaim:
    claimName: demo-data
```

### 任务 B：扩容一个卷

```bash
kubectl -n elk patch pvc data-elasticsearch-0 -p '{"spec":{"resources":{"requests":{"storage":"15Gi"}}}}'
kubectl -n elk get pvc data-elasticsearch-0      # CAPACITY 应变成 15Gi
```

**注意两件事**：

1. Longhorn 只支持**扩**，不支持缩。填小了会报 `field is immutable`。
2. PVC 变大不等于文件系统变大。进 Pod 确认：

```bash
kubectl -n elk exec data-elasticsearch-0 -- df -h /usr/share/elasticsearch/data
# 如果还是旧大小，需要扩容文件系统（ext4: resize2fs / xfs: xfs_growfs）
```

### 任务 C：给卷打快照（升级前必做）

**UI 方式**（推荐，不会打错卷）：

```
Volume → 找到卷（如 data-elasticsearch-0）→ 右侧 ⋮ → Take Snapshot → 填 name: pre-upgrade-20261213 → OK
```

**命令行方式**：

```bash
cat <<'EOF' | kubectl apply -f -
apiVersion: longhorn.io/v1beta2
kind: Snapshot
metadata:
  name: pre-upgrade-20261213
  namespace: longhorn-system
spec:
  volume: pvc-<uuid>
  labels:
    purpose: pre-upgrade
EOF
```

**成功标志**：UI 的 Volume → 点卷名 → Snapshot 列表里出现一条，Size 非 0。

恢复快照：Volume → 卷 → Snapshot → 选中 → **Revert**。**Revert 会丢掉快照之后的所有写入**，操作前先停 Pod。

### 任务 D：查哪个卷最占地方

```bash
kubectl -n longhorn-system get volumes.longhorn.io -o custom-columns=\
NAME:.metadata.name,SIZE:.spec.size,STATE:.status.state,ROBUST:.status.robustness
```

或者直接看磁盘：

```bash
du -sh /var/lib/longhorn/replicas/* 2>/dev/null | sort -h | tail -8
```

**为什么用 `du` 而不是 `df`**：Longhorn 卷是稀疏文件，`df` 看的是分配量，`du` 看的是实际写入量。

### 任务 E：清理不用的卷（腾空间）

**顺序不能错**：先删 PVC，再删 PV，最后才删数据。

```bash
# ① 确认没 Pod 在用
kubectl get pod -A -o json | grep <pvc名>

# ② 看回收策略
kubectl get pv <pv名> -o jsonpath='{.spec.persistentVolumeReclaimPolicy}{"\n"}'

# ③ 删 PVC（策略是 Delete 的话，PV 和数据会一起走）
kubectl -n <ns> delete pvc <pvc名>
```

**成功标志**：Longhorn UI 的 Volume 列表里该卷消失。

**如果是 `Retain`**：PVC 删了卷还在，要手动去 UI 删 Volume，否则空间不释放。

### 任务 F：Longhorn 自身重启（UI 打不开 / 全站卷异常）

```bash
kubectl -n longhorn-system rollout restart deploy/longhorn-ui deploy/longhorn-driver-deployer
kubectl -n longhorn-system rollout restart ds/longhorn-manager ds/longhorn-engine
kubectl -n longhorn-system get pod -w
```

**注意**：重启 manager 期间所有卷会短暂 `detached`，跑在上面的 Pod 会 IO 卡住。**不要在有写入任务时做**。

### 任务 G：加一块新盘给 Longhorn 用

```bash
# ① 宿主机上分区格式化（以 /dev/sde 为例，确认它没被 mount）
lsblk /dev/sde
mkfs.ext4 /dev/sde1

# ② 挂到一个目录
mkdir -p /data/longhorn2 && mount /dev/sde1 /data/longhorn2
echo '/dev/sde1 /data/longhorn2 ext4 defaults 0 0' >> /etc/fstab

# ③ UI → Node → 编辑节点 → Disks → Add Disk → Path 填 /data/longhorn2 → Save
```

**成功标志**：Disks 表多一行，`Scheduled=true`，`Space Available` 显示新盘容量。

## 4. 权限与角色

Longhorn 没有自己的账号体系，只有网关层 Basic Auth 一道门。**能打开 UI 的人就能删卷**。

| 操作 | 风险 |
|---|---|
| Take Snapshot / Revert | 中（Revert 会丢数据） |
| Delete Volume | 高（不可恢复） |
| Edit Node / Add Disk | 高（改错路径会让卷不可用） |

## 5. 三条红线

1. **不要在 `Robustness=degraded/faulted` 时做扩容或快照**。先修好卷再操作，否则会把异常状态固化进快照。
2. **不要删 `longhorn-system` 里的 Volume CR 来「释放空间」**。手删 CR 会留下孤儿副本目录，空间不但不释放，还会让 manager 反复报错。正确做法是删 PVC（走正常回收链路）。
3. **不要把 `/var/lib/longhorn` 放在会被 `docker system prune` 或 `podman system prune` 清理的路径下**。这块目录是块设备文件，被误删等于所有 PVC 数据蒸发。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| PVC 一直 Pending | `kubectl describe pvc <名>` | StorageClass 不存在 / 磁盘 `Scheduled=false` / 空间不足 |
| Pod `FailedMount` | `kubectl -n longhorn-system logs ds/longhorn-manager --tail=100` | 卷没 attach 上，或 iscsid 挂了 |
| 卷 `faulted` | UI → Volume → 看 Replica 列表 | 副本目录丢失 / 磁盘 IO 错误 |
| UI 打不开 | 按 network 五步定位 | 多半是 ingress-nginx 或 gateway |
| 磁盘满 | [`06-runbook/磁盘容量治理.md`](../06-runbook/磁盘容量治理.md) | 备份/日志/镜像堆积 |
| 要换盘/迁移数据 | [`06-runbook/节点磁盘扩容与容器存储迁移.md`](../06-runbook/节点磁盘扩容与容器存储迁移.md) | 需要停机迁移 |
