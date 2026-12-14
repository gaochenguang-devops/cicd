#!/usr/bin/env bash
# 第三阶段：对业务应用加压，观察真实应用 HPA 扩容
set -uo pipefail
echo "=== 启动压测 Job（8 并发，约 200 秒）==="
kubectl apply -f /root/hpa/20-load-test-app.yaml
echo
for i in $(seq 1 16); do
  T=$(date +%H:%M:%S)
  LINE=$(kubectl -n test-app get hpa maven-demo --no-headers)
  R=$(kubectl -n test-app get deploy maven-demo -o jsonpath='{.status.readyReplicas}/{.status.replicas}')
  CPU=$(kubectl -n test-app top pod -l app=maven-demo --no-headers 2>/dev/null | awk '{printf "%s ", $2}')
  echo "[$T] $LINE | ready/total=$R | pod-cpu: $CPU"
  sleep 15
done