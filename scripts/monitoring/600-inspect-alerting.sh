#!/bin/bash
set -uo pipefail
# 2026-12-14：wechat-bridge 通道已下线，本脚本改为检查 dingtalk-bridge。
echo "=== 现有告警规则（CM prometheus-config: corp-rules.yml） ==="
kubectl -n monitoring get cm prometheus-config -o jsonpath='{.data.corp-rules\.yml}'
echo
echo "=== Alertmanager 配置 ==="
kubectl -n monitoring get cm alertmanager-config -o jsonpath='{.data.alertmanager\.yml}'
echo
echo "=== dingtalk-bridge 实现（前 200 字节） ==="
kubectl -n monitoring get cm dingtalk-bridge-src -o jsonpath='{.data}' 2>/dev/null | head -c 200
echo
kubectl -n monitoring get deploy dingtalk-bridge -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}{.spec.template.spec.containers[0].command}{"\n"}' 2>/dev/null
echo "=== bridge 相关 ConfigMap ==="
kubectl -n monitoring get cm | grep -i bridge
