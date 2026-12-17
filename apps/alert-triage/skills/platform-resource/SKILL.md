---
name: platform-resource
description: 节点磁盘、inode、内存、CPU 与持久卷类告警的处置规范，含清理优先级与容量治理
version: 1.0.0
tags: [node, disk, filesystem, inode, memory, cpu, load, longhorn, pvc, volume, 存储, 节点]
tools: [prometheus_query_range, k8s_list_pods, k8s_list_events]
references:
  - references/cleanup-order.md
---

# 节点与存储资源告警处置规范

## 磁盘告警的三条铁律
1. **先看增长斜率，再看绝对值**。62% 八小时涨到 91% 比 89% 横盘危险得多。
2. **先止血再根治**。truncate 日志 30 秒完成；改 kubelet 参数要重启，别在告警期间做。
3. **区分 inode 与容量**。`df -h` 有空间但 `df -i` 100% 一样写不进去，此时删大文件没用，要删多文件。

## 根分区常见占用来源（按概率排序）
| 路径 | 原因 | 治标 | 治本 |
|---|---|---|---|
| /var/log/pods | 容器日志未轮转 | truncate 最大 10 个 | containerLogMaxSize=50Mi, MaxFiles=3 |
| /var/lib/containerd | 镜像/图层堆积 | crictl rmi --prune | kubelet imageGC 阈值 + Harbor 保留策略 |
| /var/lib/prometheus, thanos data | TSDB 无容量上限 | 删旧 block | retention.size 设 70% 水位 |
| /var/lib/longhorn | 卷副本与快照 | 清快照 | 副本数/调度标签治理 |
| /tmp, /var/tmp | 安装包、临时备份 | 直接删 | 定期清理任务 |

## 内存/CPU/负载
- 先 `kubectl top pod -A --sort-by=memory | head -15` 找大户，不要先怀疑内核。
- 无 limit 的负载是首要怀疑对象；有 limit 但使用率贴着 limit 的，下一个就是 OOMKilled。
- load 高但 CPU 不高 → 看 IO（`vmstat 1` 的 wa、`iostat -x` 的 %util）。

## Longhorn / PVC
- degraded 但业务正常：**先补副本，不要重启工作负载**（重启会加重重建负担）。
- 节点可用空间 < 25% 时 Longhorn 拒绝重建副本，必须先腾空间。
- PVC 扩容后 Pod 内看不到新容量：确认 StorageClass allowVolumeExpansion 与文件系统 resize。

## 禁止
- 不要 `rm -rf /var/lib/containerd/*`，会把运行中的容器元数据一起删掉。
- 不要在告警期间做 kubelet 重启，先腾出 10% 空间再改配置。
