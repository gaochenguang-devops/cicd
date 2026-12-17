## 磁盘清理优先顺序（从安全到危险）

1. 容器日志 truncate（不中断容器）
2. 已删除 Pod 的日志目录、Evicted Pod 残留
3. 未使用镜像 crictl rmi --prune
4. 旧 TSDB block、旧备份、旧构建产物
5. Longhorn 快照（确认无备份依赖）
6. 大文件定位后删除（du -xh 排序）

绝对不能删：
- /var/lib/etcd
- /var/lib/kubelet/pods 下运行中容器目录
- /var/lib/containerd 的 snapshots 元数据（只能通过 crictl 清理）

安全线：节点可用空间保持在 25% 以上，否则 Longhorn 拒绝重建副本、镜像拉取也会失败。
