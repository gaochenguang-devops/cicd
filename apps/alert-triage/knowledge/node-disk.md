# 节点与磁盘故障知识库

## NodeFilesystemAlmostOutOfSpace：根分区水位
阈值分层：85% warning、92% critical。真正危险的不是百分比而是增长速度与剩余绝对值（< 5G 就很危险，因为镜像和日志写入是突发式的）。

排查顺序（严格按此顺序，每条都有明确产出）：
1. `df -hT`：确认是哪个挂载点、什么文件系统（overlay 与 ext4 的清理方式不同）。
2. `df -i`：inode 是否耗尽。inode 满时 `df -h` 可能还有空间，此时删大文件无效。
3. `du -xh --max-depth=3 / 2>/dev/null | sort -h | tail -20`：定位到目录级。
4. 对 /var/log/pods：`du -sh /var/log/pods/*/* | sort -h | tail`，找单个超大日志。

清理优先级（从安全到危险）：
- 容器日志 truncate（`truncate -s 0 <file>`）：不中断容器，立即释放。
- Evicted/Completed 的 Pod 残留与 `/var/log/pods` 下已删除 Pod 的目录。
- 镜像 GC（`crictl rmi --prune`）：会重新拉取，注意 Harbor 可达。
- 旧备份、旧 TSDB block、旧构建产物。
- 绝不删 `/var/lib/etcd`、`/var/lib/kubelet/pods` 里运行中容器的目录。

治本配置：
- kubelet：`containerLogMaxSize: 50Mi`、`containerLogMaxFiles: 3`、`imageGCHighThresholdPercent: 80`、`imageGCLowThresholdPercent: 70`。
- Prometheus/Thanos：`retention.size: 20GB` 与 `retention.time` 同时设，取先到者。
- 日志统一走 ELK，容器日志只保留短窗口。

## NodeMemoryPressure / 内存告警
先分「节点已用」与「Pod requests 之和」。requests 之和接近节点容量时，即使实际用量不高也会调度失败；实际用量高则很快触发驱逐。
`kube_pod_container_status_last_terminated_reason{reason="OOMKilled"}` 是判定 OOM 的直接证据。
无 limit 的 Pod 是首要怀疑对象。

## NodeCPUHigh / NodeLoadHigh
CPU 高但 load 正常 → 计算密集，正常现象，看是否影响 SLO。
load 高但 CPU 不高 → IO 等待。`vmstat 1 3` 看 wa，`iostat -x 1` 看 %util 与 await。
单节点持续高：查是否有构建任务、压测、CronJob 批量任务落在该节点，用 taint 隔离。

## Longhorn 卷 degraded
判据：`longhorn_volume_robustness{volume="<name>"} != 1`。
先看原因：节点离线、副本所在磁盘空间不足、副本重建中。
处置：节点可用空间低于 25% 会拒绝重建副本，必须先腾空间；业务正常时不要重启工作负载，重启会同时丢失内存缓存并加重重建 IO。
