#!/usr/bin/env bash
# 第五阶段：撤压，确认自动缩回 minReplicas，并汇总两套 HPA 的事件
set -uo pipefail
echo "=== 撤掉压测 Job ==="
kubectl -n test-app delete job load-maven-demo --ignore-not-found --wait=true
echo
for i in $(seq 1 10); do
  T=$(date +%H:%M:%S)
  LINE=$(kubectl -n test-app get hpa maven-demo --no-headers)
  R=$(kubectl -n test-app get deploy maven-demo -o jsonpath='{.status.readyReplicas}/{.status.replicas}')
  echo "[$T] $LINE | ready/total=$R"
  sleep 20
done
echo
echo "=== test-app HPA 事件 ==="
kubectl -n test-app describe hpa maven-demo | sed -n '/Events/,$p'
echo
echo "=== hpa-demo HPA 事件 ==="
kubectl -n hpa-demo describe hpa cpu-burner | sed -n '/Events/,$p'