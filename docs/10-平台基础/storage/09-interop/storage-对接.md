---
title: storage 对接
service: storage
type: interop
env: [all]
version: 1.12.2
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/storage/
---

# storage 对接

## 1 我在链路里的位置

**L1 集群底座，所有有状态产品的公共依赖。** Longhorn 提供 StorageClass，PVC 落到 `/data` 盘。

```
宿主磁盘 sde → /data
   ├── /data/k8s/longhorn   ← Longhorn 数据（副本 1）
   ├── /data/jenkins        ← hostPath
   └── /data/monitoring/prometheus ← hostPath

Longhorn → SC longhorn / longhorn-static
   ├── elk（elasticsearch 10Gi）
   ├── harbor（registry 30Gi + db/redis/trivy/joblog）
   ├── keycloak（pg 5Gi）
   ├── openproject（pg 5Gi + assets 4Gi）
   ├── sonarqube（10Gi + 5Gi + 1Gi）
   ├── artifactory（20Gi + 5Gi）
   ├── nexus（10Gi）
   └── tracing（jaeger 5Gi）
```

## 2 上下游

| 方向 | 对象 | 契约 | 说明 |
|---|---|---|---|
| 上游 | 宿主 `/data` 分区 | 文件系统 | 没有独立盘就无卷可建 |
| 下游 | 9 个有状态产品 | SC `longhorn`，`ReadWriteOnce` | |
| 下游 | Longhorn UI | `https://longhorn.corp.local`（Basic） | 查卷/快照 |
| 下游 | Prometheus | `longhorn-backend` 指标 | 目前未抓（缺口） |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| StorageClass | `longhorn`（默认）、`longhorn-static` | `longhorn-static` 只用于接管已有卷 |
| 副本数 | **1** | 单节点只能 1，写 2 会永远 `degraded` |
| 数据路径 | `/data/k8s/longhorn` | 改路径要改 `default-data-path` 并重启 |
| 快照保留 | 3 小时周期（SC 注解） | 快照与数据同盘，**不能当备份** |
| 访问模式 | RWO | 同一卷不能同时挂两个 Pod（除 RWX 场景） |

**单节点下副本 1 的代价**：任何盘级损坏 = 数据全丢，没有副本可恢复。所以 [备份](../../backup/09-interop/backup-对接.md) 是唯一保命手段。

## 4 关键配置

```yaml
# 用默认 SC 就够了，不要手写 storageClassName 拼错
kind: PersistentVolumeClaim
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: longhorn
  resources:
    requests:
      storage: 10Gi
```

```bash
# 改默认副本数（单节点必须 1，这是硬约束）
kubectl -n longhorn-system get setting default-replica-count -o yaml
```

## 5 自检

```bash
# ① Longhorn 自身健康
kubectl -n longhorn-system get pod -o wide | grep -v Running
# 看到什么算成功：无输出（全部 Running）

# ② 卷状态
kubectl -n longhorn-system get volumes.longhorn.io -o custom-columns=NAME:.metadata.name,STATE:.status.state,ROBUST:.status.robustness
# 看到什么算成功：attached/healthy，没有 faulted/degraded

# ③ PVC 是否都绑定
kubectl get pvc -A --no-headers | grep -v Bound
# 看到什么算成功：无输出

# ④ 盘空间
df -h /data
# 看到什么算成功：Use% < 80%

# ⑤ 一次真实读写（建个 10Mi 的卷再删）
kubectl -n default apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: probe-pvc}
spec: {accessModes: [ReadWriteOnce], storageClassName: longhorn, resources: {requests: {storage: 10Mi}}}
EOF
kubectl -n default get pvc probe-pvc
# 看到什么算成功：STATUS=Bound；验证完 kubectl -n default delete pvc probe-pvc
```

## 6 相关

- [storage 说明](../01-guide/storage-说明.md)
- [磁盘容量治理](../06-runbook/磁盘容量治理.md)
- [节点磁盘扩容与容器存储迁移](../06-runbook/节点磁盘扩容与容器存储迁移.md)
- [存储与备份对接](../../../70-关联与对接/interop/07-config/存储与备份对接.md)
- [backup 对接](../../backup/09-interop/backup-对接.md)
