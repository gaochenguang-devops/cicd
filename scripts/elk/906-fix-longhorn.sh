#!/bin/bash
# 修 Longhorn 磁盘 Schedulable=False：默认要求保留 25% 空间（约 17G），
# 而节点只剩 12.4G，导致 ES 的 10Gi 卷副本无法调度 → pod 卡 Init、卷 detached。
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}

echo "=== 改前 ==="
kubectl -n longhorn-system get setting storage-minimal-available-percentage -o jsonpath='{.value}'; echo

# 10% ≈ 6.8G，低于当前可用 12.4G，副本就能调度了
kubectl -n longhorn-system patch settings storage-minimal-available-percentage --type merge -p '{"value":"10"}'

echo "=== 等 Longhorn 重新计算磁盘状态（30s）==="
sleep 30
kubectl -n longhorn-system get nodes.longhorn.io pxe-boot-test-1 \
  -o jsonpath='{range .status.diskStatus}{.diskName}{" schedulable="}{.conditions[?(@.type=="Schedulable")].status}{"\n"}{end}' 2>/dev/null

echo ""
echo "=== 重建 ES pod ==="
kubectl -n elk delete pod elasticsearch-0 --ignore-not-found
sleep 10
kubectl -n elk get pods -o wide | head -6