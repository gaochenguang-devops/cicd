#!/usr/bin/env bash
# 提高单节点 kubelet 的 maxPods（110 → 250），解决 PodDensityHigh 的真实容量瓶颈
set -uo pipefail
F=/var/lib/kubelet/config.yaml
cp -a $F /root/mon-backup/kubelet-config.yaml.$(date +%H%M%S)
echo "备份: /root/mon-backup/kubelet-config.yaml.*"

if grep -q "^maxPods:" $F; then
  sed -i 's/^maxPods:.*/maxPods: 250/' $F
else
  printf '\n# 2026-12-12 单节点承载 110+ Pod，kubelet 默认 110 已到顶（PodDensityHigh 数据来源）\nmaxPods: 250\n' >> $F
fi
grep -n "maxPods" $F

echo "=== 重启 kubelet（不重启容器）==="
systemctl restart kubelet
for i in $(seq 1 20); do
  st=$(kubectl get node pxe-boot-test-1 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
  [ "$st" = "True" ] && break
  sleep 3
done
echo "  node Ready=$st"
sleep 5
kubectl get node -o custom-columns='NAME:.metadata.name,ALLOC_PODS:.status.allocatable.pods'
echo "=== Pod 是否都被重建（应全部保持原 AGE，无重启）==="
kubectl get pods -A --no-headers | awk '$4 ~ /^[0-9]+s$/ || $4 ~ /^[0-9]m$/ {print "  新建:",$0}' | head -5
echo "  当前 Pod 总数: $(kubectl get pods -A --no-headers | wc -l)"
echo "=== kubelet 状态 ==="
systemctl is-active kubelet