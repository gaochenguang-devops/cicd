---
title: 存储运维手册
service: storage
type: ops
env: [dev, test, prod]
version: Longhorn v1.12.2
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/longhorn/
---

# 存储运维手册

> 两套存储并存：**17 个手工 static PV**（hostPath 绑 `/data`）和 **Longhorn 动态卷**（目前只有 Jaeger 的 5Gi）。这篇讲怎么盯着它们，别等写满了才发现。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| PV/PVC 的绑定关系、容量、回收策略 | 卷里装的数据本身（各中间件的备份见 `10-平台基础/backup/`） |
| Longhorn 副本、快照、`degraded` 卷处理 | 节点磁盘扩容（见 `06-排障/节点磁盘扩容与容器存储迁移.md`） |
| `/data` 目录容量与清理 | 业务 Pod 的挂载点选择 |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | PVC 全绑定 | `kubectl get pvc -A` | 18 个全部 `Bound` | `Pending` 看 `kubectl describe pvc` 的 Events |
| 2 | PV 状态 | `kubectl get pv` | 全部 `Bound`，无 `Released` 堆积 | `Released` 的 PV 手工清理（见 §6） |
| 3 | Longhorn 组件 | `kubectl -n longhorn-system get pod` | 全 `Running`（`instance-manager` 每节点一个） | 先看 `longhorn-manager` 日志 |
| 4 | 卷健康 | `kubectl -n longhorn-system get volumes.longhorn.io` | `state=attached`、`robustness=healthy` | `degraded` 见 §4 |
| 5 | `/data` 容量 | `df -h /data` | < 80% | 按子目录排序找大头：`du -sh /data/* \| sort -h` |
| 6 | inode | `df -i /data` | < 80% | 小文件多（日志、缓存）会先耗 inode |

## 3. 存量分布（心里要有数）

| PVC | 命名空间 | 容量 | 类型 | 说明 |
| --- | --- | --- | --- | --- |
| `harbor-registry` | harbor | 30Gi | static hostPath | 镜像层，最大的一个 |
| `sonarqube-data` 等 | sonarqube | 10Gi 级 | static hostPath | 索引与插件 |
| `jenkins-home` | jenkins | 20Gi 级 | static hostPath | job 与 maven 缓存 |
| `jaeger-badger` | tracing | 5Gi | **Longhorn** | 唯一动态卷，单节点下 `degraded` |

> 迁移节点时，**static PV 指向的 `/data` 必须一起搬**，否则所有中间件起来都是空库。这是本集群最容易踩的坑。

## 4. Longhorn `degraded` 怎么处理

单节点跑 3 副本必然 `degraded`（没地方放另外两份）。两种收尾：

```bash
# 方案 A（推荐）：把默认副本数改成 1，此后新建卷不再 degraded
kubectl -n longhorn-system patch setting default-replica-count \
  --type merge -p '{"value":"1"}'

# 方案 B：只把现有卷的副本数降下来
kubectl -n longhorn-system patch volumes.longhorn.io jaeger-badger \
  --type merge -p '{"spec":{"numberOfReplicas":1}}'
```

做完在 UI（`https://longhorn.corp.local`）确认 `robustness` 从 `degraded` 变 `healthy`。

## 5. 快照与备份

- 卷快照：Longhorn UI → Volume → Create Snapshot，或 `kubectl -n longhorn-system` 建 `snapshots.longhorn.io`
- 备份目标：**当前 `backupTarget` 为空**（未接对象存储），所以只有本地快照，节点炸了就没了
- 真正的数据保护靠 `10-平台基础/backup/` 的导出式备份（`mysqldump` / `pg_dump` / `etcd snapshot` / 目录打包）

## 6. 清理 Released PV（会误删数据，先确认）

```bash
# 1. 找出来
kubectl get pv | grep Released

# 2. 确认它的 claim 已经不在了
kubectl get pvc -A | grep <claim-name>   # 应无输出

# 3. 再删（删 PV 只是删 K8s 对象，hostPath 上的数据要另外手工删）
kubectl delete pv <pv-name>
```

## 7. 容量水位

| 位置 | 当前 | 预警线 | 到线动作 |
| --- | --- | --- | --- |
| `/`（64G） | 67% | 80% | 清 `/var/log`、旧镜像、`/root` 下的临时包 |
| `/data`（20G 已用，含 harbor 15G） | — | 80% | Harbor 执行垃圾回收（见 `harbor/10-运维/`） |
| `/var/lib/containerd`（100G） | 47% | 80% | `crictl rmi --prune` |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每周 | 看 PVC/PV 状态；看 `/data` 增长趋势 |
| 每月 | Longhorn 卷快照一次；清理 `Released` PV；Harbor GC |
| 每季 | 恢复演练：挑一个 static PV 的中间件，从备份恢复到临时目录验证可读 |

## 9. 变更与回退

- 新增卷：优先用 Longhorn SC（`storageClassName: longhorn`），别再手工建 hostPath PV
- 扩卷：Longhorn 支持在线扩容（`kubectl patch pvc`），hostPath 不支持，只能改 PV 大小后重挂
- 回退：见 `05-回退/`；磁盘层面的回退就是恢复备份，见 `10-平台基础/backup/`

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| Pod 卡 `Pending` 且事件提到 `volume` | `kubectl get pvc <pvc> -o yaml` | PVC 未绑定、SC 不存在 |
| 中间件启动后是空库 | `ls /data/<产品>` | static PV 的 hostPath 指错，或节点迁移没搬 `/data` |
| Longhorn 卷 `faulted` | Longhorn UI 看 Replica | 副本所在磁盘满 / 目录被误删 |
| `No space left on device` | `df -h`、`df -i` | 根盘或 containerd 盘满，见对应排障文档 |