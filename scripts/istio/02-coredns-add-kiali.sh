#!/usr/bin/env bash
# 把 kiali.corp.local 加进集群内 CoreDNS 的 corp.local 权威区
set -euo pipefail

HOSTS=$(kubectl -n kube-system get cm coredns-corp-hosts -o jsonpath='{.data.corp\.hosts}')
if echo "$HOSTS" | grep -q "kiali.corp.local"; then
  echo "已存在 kiali.corp.local，跳过"
else
  NEW="$HOSTS 192.168.200.210 kiali.corp.local"
  # 规范化：多行/多空格压成单行
  NEW=$(echo "$NEW" | tr '\n' ' ' | tr -s ' ')
  kubectl -n kube-system create cm coredns-corp-hosts --from-literal="corp.hosts=$NEW" \
    --dry-run=client -o yaml | kubectl apply -f -
  echo "已写入"
fi

echo "=== 生效后内容"
kubectl -n kube-system get cm coredns-corp-hosts -o jsonpath='{.data.corp\.hosts}'; echo

echo "=== 等 CoreDNS 重载配置（10s）"
sleep 10
echo "=== 集群内解析测试"
kubectl -n istio-system run dns-probe-$RANDOM --rm -i --restart=Never --image=harbor.corp.local/library/busybox:1.36 \
  --command -- nslookup kiali.corp.local 2>&1 | tail -6 || true