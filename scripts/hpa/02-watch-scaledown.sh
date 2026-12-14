#!/usr/bin/env bash
# 第二阶段：把负载改成空闲，观察 HPA 缩容（stabilization 60s）
set -uo pipefail
echo "=== 改 workload 为空闲（sleep），模拟流量退去 ==="
kubectl -n hpa-demo patch deploy cpu-burner --type json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/command","value":["/bin/sh","-c","sleep 86400"]}]'
echo
for i in $(seq 1 13); do
  T=$(date +%H:%M:%S)
  LINE=$(kubectl -n hpa-demo get hpa cpu-burner --no-headers)
  R=$(kubectl -n hpa-demo get deploy cpu-burner -o jsonpath='{.status.readyReplicas}/{.status.replicas}')
  TOP=$(kubectl -n hpa-demo top pod --no-headers 2>/dev/null | awk '{printf "%s ", $2}')
  echo "[$T] $LINE | ready/total=$R | pod-cpu: $TOP"
  sleep 15
done