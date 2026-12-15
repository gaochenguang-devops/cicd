#!/bin/bash
set -uo pipefail
# Gateway API 入口：回滚到 nginx gateway（保留 Gateway API 资源，只让出 VIP，可逆）
# 用法：bash scripts/gateway/552-rollback-gateway-api.sh
VIP=${GWAPI_VIP:-192.168.200.210}
STASH=${GWAPI_STASH_IP:-192.168.200.212}

echo "=== 1) Gateway 让出 $VIP，临时挂到 $STASH ==="
kubectl -n gateway patch gateway corp --type=merge -p "{\"spec\":{\"addresses\":[{\"type\":\"IPAddress\",\"value\":\"$STASH\"}]}}"
for i in $(seq 1 15); do
  ip=$(kubectl -n gateway get svc corp-istio -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
  [ "$ip" = "$STASH" ] && { echo "  corp-istio 已迁到 $ip"; break; }
  sleep 3
done
kubectl -n gateway get svc corp-istio -o custom-columns='SVC:.metadata.name,EXTERNAL-IP:.status.loadBalancer.ingress[*].ip'

echo "=== 2) 旧 nginx gateway 拉回 $VIP 并起 2 副本 ==="
kubectl -n gateway patch svc gateway -p "{\"metadata\":{\"annotations\":{\"metallb.universe.tf/loadBalancerIPs\":\"$VIP\"}}}"
kubectl -n gateway scale deploy/gateway --replicas=2
kubectl -n gateway rollout status deploy/gateway --timeout=180s
kubectl -n gateway get svc gateway -o custom-columns='SVC:.metadata.name,EXTERNAL-IP:.status.loadBalancer.ingress[*].ip'

echo "=== 3) 验证入口已回到 nginx（server 头应为 nginx）==="
for i in $(seq 1 10); do
  s=$(curl -k -s -I --resolve harbor.corp.local:443:$VIP https://harbor.corp.local/ --max-time 10 | grep -i '^server:' | tr -d '\r')
  echo "  $s"
  echo "$s" | grep -qi nginx && break
  sleep 5
done
c=$(curl -k -s -o /dev/null -w '%{http_code}' --resolve harbor.corp.local:443:$VIP https://harbor.corp.local/ --max-time 15)
echo "  harbor 回归: $c"
echo
echo "回滚完成。若要重新切回 Gateway API：bash scripts/gateway/550-apply-gateway-api.sh 后把 addresses 改回 $VIP"