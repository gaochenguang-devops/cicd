#!/usr/bin/env bash
set -uo pipefail
echo "=== monitoring 命名空间 CM ==="
kubectl -n monitoring get cm
echo
echo "=== 规则文件 CM 名 ==="
for cm in $(kubectl -n monitoring get cm -o name | cut -d/ -f2); do
  if kubectl -n monitoring get cm "$cm" -o jsonpath='{.data}' 2>/dev/null | grep -q "corp-rules"; then echo "  $cm 含 corp-rules"; fi
done
echo
echo "=== blackbox 目标（抓取配置里的 podinfo/webapp）==="
kubectl -n monitoring get cm -o yaml 2>/dev/null | grep -n "podinfo\|webapp\|blackbox" | head -40
echo
echo "=== Alertmanager 配置里的 webhook ==="
kubectl -n monitoring get cm -o yaml 2>/dev/null | grep -n "webhook\|url:\|receivers" | head -40