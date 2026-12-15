#!/bin/bash
set -uo pipefail
# Gateway API 入口：回归验证（19 站点 + 认证 + 路由状态 + 仓库一致性）
# 用法：VIP=192.168.200.210 bash scripts/gateway/551-verify-gateway-api.sh
VIP=${GWAPI_VIP:-192.168.200.210}
USER_NAME=${GATEWAY_BASIC_USER:-monitoring}
PASS=${GATEWAY_BASIC_PASS:-}
BAD=0

echo "=== 1) 资源状态 ==="
kubectl -n gateway get gateway corp -o custom-columns='NAME:.metadata.name,ADDR:.status.addresses[*].value'
kubectl -n gateway get deploy auth-proxy corp-istio gateway -o custom-columns='NAME:.metadata.name,READY:.status.readyReplicas'
echo "  HTTPRoute 总数: $(kubectl get httproute -A --no-headers 2>/dev/null | wc -l)"
echo "  未 Accepted:    $(kubectl get httproute -A -o jsonpath='{range .items[*]}{range .status.parents[*]}{.conditions[?(@.type=="Accepted")].status}{"\n"}{end}{end}' 2>/dev/null | grep -c False)"
echo "  未 Resolved:    $(kubectl get httproute -A -o jsonpath='{range .items[*]}{range .status.parents[*]}{.conditions[?(@.type=="ResolvedRefs")].status}{"\n"}{end}{end}' 2>/dev/null | grep -c False)"

echo
echo "=== 2) 19 站点（无凭据 / 带凭据）==="
for h in gitlab jenkins harbor sonar artifactory argocd keycloak ldapadmin grafana jaeger openproject nexus rancher longhorn prometheus alertmanager thanos kibana kiali; do
  a=$(curl -k -s -o /dev/null -w '%{http_code}' --resolve $h.corp.local:443:$VIP https://$h.corp.local/ --max-time 15)
  if [ -n "$PASS" ]; then
    b=$(curl -k -s -o /dev/null -w '%{http_code}' -u "$USER_NAME:$PASS" --resolve $h.corp.local:443:$VIP https://$h.corp.local/ --max-time 20)
  else
    b="-"
  fi
  case "$a" in 200|301|302|303|401|403) ;; *) BAD=$((BAD+1)); echo "  ★ $h 无凭据 = $a";; esac
  printf '  %-13s %-4s %s\n' "$h" "$a" "$b"
done

echo
echo "=== 2b) maven-demo（原 .200 入口，已迁到本 VIP，http + https）==="
for h in maven-demo-dev maven-demo-prod; do
  a=$(curl -s -o /dev/null -w '%{http_code}' -H "Host: $h.corp.local" http://$VIP/actuator/health --max-time 10)
  b=$(curl -k -s -o /dev/null -w '%{http_code}' --resolve $h.corp.local:443:$VIP https://$h.corp.local/actuator/health --max-time 10)
  printf '  %-16s http=%-4s https=%s\n' "$h" "$a" "$b"
  [ "$a" = "200" ] || BAD=$((BAD+1))
  [ "$b" = "200" ] || BAD=$((BAD+1))
done

echo
echo "=== 3) 80 端口跳转 ==="
c=$(curl -s -o /dev/null -w '%{http_code}' --resolve harbor.corp.local:80:$VIP http://harbor.corp.local/ --max-time 10)
echo "  harbor:80 -> $c（期望 301）"
[ "$c" = "301" ] || BAD=$((BAD+1))

echo
echo "=== 4) 仓库清单与线上一致性 ==="
DIR=${GWAPI_DIR:-manifests/gateway-api}
if [ -d "$DIR" ]; then
  for f in 10-gateway 20-auth-proxy 30-routes-redirect 31-routes-public 32-routes-auth 33-routes-maven-demo; do
    out=$(kubectl diff -f "$DIR/$f.yaml" 2>&1)
    if [ -z "$out" ]; then echo "  $f 一致"; else echo "  ★ $f 与线上有差异"; BAD=$((BAD+1)); fi
  done
else
  echo "  跳过（未在仓库根执行）"
fi

echo
echo "=== 5) 入口收敛校验（2026-12-15：ingress-nginx 与 istio-ingressgateway 已回收）==="
ing=$(kubectl get ingress -A --no-headers 2>/dev/null | grep -c . || true)
echo "  Ingress 数量: $ing（期望 0）"
[ "$ing" = "0" ] || BAD=$((BAD+1))
igw=$(kubectl -n istio-system get deploy istio-ingressgateway --no-headers 2>/dev/null | grep -c . || true)
echo "  istio-ingressgateway Deployment: $igw（期望 0）"
[ "$igw" = "0" ] || BAD=$((BAD+1))
lb=$(kubectl get svc -A --no-headers 2>/dev/null | awk '$3=="LoadBalancer"' | wc -l)
echo "  LoadBalancer Service: $lb（期望 2 = corp-istio:210 + 旧 gateway:213 回滚态）"

echo
if [ $BAD -eq 0 ]; then echo "结论：全部通过"; exit 0; else echo "结论：$BAD 项异常"; exit 1; fi