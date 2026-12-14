#!/usr/bin/env bash
set -uo pipefail
echo "=== 节点可分配 Pod ==="
kubectl get node -o custom-columns='NAME:.metadata.name,PODS:.status.allocatable.pods,RUNNING:.status.capacity.pods'
echo "=== 实际 Pod 数（kube_pod_info）==="
kubectl get pods -A --no-headers | wc -l
echo "=== CNI ==="
ls /etc/cni/net.d/ 2>/dev/null
echo "=== kubelet 配置里的 maxPods ==="
grep -n "maxPods" /var/lib/kubelet/config.yaml || echo "  未显式设置（默认 110）"
echo "=== kubelet 启动参数 ==="
grep -o "\-\-max-pods=[0-9]*" /var/lib/kubelet/kubeadm-flags.env 2>/dev/null || echo "  kubeadm-flags 无 max-pods"
echo "=== IP 池余量（calico，若有）==="
kubectl get ippools.crd.projectcalico.org -o custom-columns='NAME:.metadata.name,CIDR:.spec.cidr,BLOCK:.spec.blockSize' 2>/dev/null || echo "  非 calico 或无 CRD"