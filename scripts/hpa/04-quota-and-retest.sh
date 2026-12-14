#!/usr/bin/env bash
# 第四阶段：放开 test-app 配额后重跑压测，验证副本真正落地
set -uo pipefail
echo "=== 1) 调整 test-app 配额（原 limits.cpu=4 挡住扩容）==="
kubectl -n test-app patch resourcequota env-quota --type merge -p \
 '{"spec":{"hard":{"requests.cpu":"4","requests.memory":"4Gi","limits.cpu":"8","limits.memory":"8Gi"}}}'
sleep 3
kubectl -n test-app get resourcequota env-quota

echo
echo "=== 2) 清理上一次压测 Job，等旧 Pod 退出 ==="
kubectl -n test-app delete job load-maven-demo --ignore-not-found --wait=true
sleep 5

echo "=== 3) 重新加压 ==="
kubectl apply -f /root/hpa/20-load-test-app.yaml
echo
for i in $(seq 1 14); do
  T=$(date +%H:%M:%S)
  LINE=$(kubectl -n test-app get hpa maven-demo --no-headers)
  R=$(kubectl -n test-app get deploy maven-demo -o jsonpath='{.status.readyReplicas}/{.status.replicas}')
  CPU=$(kubectl -n test-app top pod -l app=maven-demo --no-headers 2>/dev/null | awk '{printf "%s ", $2}')
  echo "[$T] $LINE | ready/total=$R | pod-cpu: $CPU"
  sleep 15
done
echo
echo "=== 4) 当前 Pod 分布 ==="
kubectl -n test-app get pod -l app=maven-demo -o wide