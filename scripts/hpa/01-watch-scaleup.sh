#!/usr/bin/env bash
# 观察 HPA 扩容过程：每 10s 打一次时间、HPA 状态、副本数、各 Pod CPU
set -uo pipefail
for i in $(seq 1 14); do
  T=$(date +%H:%M:%S)
  LINE=$(kubectl -n hpa-demo get hpa cpu-burner --no-headers)
  R=$(kubectl -n hpa-demo get deploy cpu-burner -o jsonpath='{.status.readyReplicas}/{.status.replicas}')
  TOP=$(kubectl -n hpa-demo top pod --no-headers 2>/dev/null | awk '{printf "%s ", $2}')
  echo "[$T] $LINE | ready/total=$R | pod-cpu: $TOP"
  sleep 10
done