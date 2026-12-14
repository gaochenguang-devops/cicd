#!/usr/bin/env bash
# 规范化 coredns-corp-hosts：一条记录一行，去重 IP，补 kiali
set -euo pipefail

CUR=$(kubectl -n kube-system get cm coredns-corp-hosts -o jsonpath='{.data.corp\.hosts}')
echo "旧：$CUR"

# 拆词：过滤掉纯 IP 词，剩下的都是域名，统一挂到 192.168.200.210
NAMES=$(echo "$CUR" | tr ' ' '\n' | grep -v '^$' | grep -vE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | sort -u)
echo "$NAMES" | grep -qx 'kiali.corp.local' || NAMES=$(printf "%s\nkiali.corp.local" "$NAMES")
NAMES=$(echo "$NAMES" | sort -u)

NEW=$(echo "$NAMES" | tr '\n' ' ' | sed 's/ $//')
echo "新：192.168.200.210 $NEW"

kubectl -n kube-system create cm coredns-corp-hosts \
  --from-literal="corp.hosts=192.168.200.210 $NEW" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "=== 等 CoreDNS 重载（10s）"; sleep 10
echo "=== 从 gateway Pod 内解析"
GW=$(kubectl -n gateway get pod -l app=gateway -o jsonpath='{.items[0].metadata.name}')
kubectl -n gateway exec "$GW" -c nginx -- nslookup kiali.corp.local 2>&1 | tail -6