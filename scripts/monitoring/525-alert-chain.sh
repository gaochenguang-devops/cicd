#!/bin/bash
set -uo pipefail
# 2026-12-14：企业微信通道下线，本脚本改为验证 AM → dingtalk-bridge 链路。
echo "=== 注入 critical 告警，验证 AM → dingtalk-bridge 链路 ==="
kubectl -n monitoring exec deploy/alertmanager -- amtool --alertmanager.url=http://localhost:9093 \
  alert add alertname="ChainSmokeTest" severity=critical instance="chain-test" \
  --annotation description="验证 Alertmanager→dingtalk-bridge 转换链路" 2>&1 | tail -2
sleep 45
echo "=== 桥接日志（应看到渲染后的中文文本；errcode=310000 表示钉钉机器人 IP 白名单未放行） ==="
POD=$(kubectl -n monitoring get pod -l app=dingtalk-bridge --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}')
kubectl -n monitoring logs "$POD" --tail=15 | tail -8
echo "=== 清理测试告警 ==="
kubectl -n monitoring exec deploy/alertmanager -- amtool --alertmanager.url=http://localhost:9093 alert resolve alertname="ChainSmokeTest" instance="chain-test" 2>&1 | tail -1
kubectl -n monitoring exec deploy/alertmanager -- amtool --alertmanager.url=http://localhost:9093 alert resolve alertname="SmokeTest" instance="smoke-1" 2>&1 | tail -1
