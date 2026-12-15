#!/bin/bash
set -uo pipefail
# Gateway API 入口：安装/更新（幂等，可重复执行）
# 用法（仓库根）：      bash scripts/gateway/550-apply-gateway-api.sh
#       （服务器上）：  GWAPI_DIR=/root/gwapi-repo bash 550-apply-gateway-api.sh
DIR=${GWAPI_DIR:-manifests/gateway-api}

echo "=== 0) 前置检查 ==="
command -v kubectl >/dev/null || { echo "  FAIL kubectl 不存在"; exit 1; }
ls "$DIR/10-gateway.yaml" >/dev/null 2>&1 || { echo "  FAIL 找不到 $DIR/10-gateway.yaml"; exit 1; }
kubectl get gatewayclass istio >/dev/null 2>&1 || { echo "  FAIL GatewayClass istio 不存在（istiod 未启用 Gateway API）"; exit 1; }
kubectl -n gateway get secret gateway-tls >/dev/null 2>&1 || { echo "  FAIL 缺 Secret gateway/gateway-tls"; exit 1; }
kubectl -n gateway get secret gateway-basic-auth >/dev/null 2>&1 || { echo "  FAIL 缺 Secret gateway/gateway-basic-auth"; exit 1; }
echo "  ok"

echo "=== 1) Gateway API CRD（已装则跳过）==="
if kubectl get crd gateways.gateway.networking.k8s.io >/dev/null 2>&1; then
  echo "  已安装，跳过"
else
  kubectl apply --server-side -f "$DIR/00-crds.yaml"
  echo "  等待 GatewayClass 注册"
  for i in $(seq 1 20); do
    kubectl get gatewayclass istio >/dev/null 2>&1 && break
    sleep 3
  done
fi
kubectl get gatewayclass 2>/dev/null | grep -E 'NAME|istio'

echo "=== 2) Gateway ==="
kubectl apply -f "$DIR/10-gateway.yaml"

echo "=== 3) 认证中间件 ==="
kubectl apply -f "$DIR/20-auth-proxy.yaml"
kubectl -n gateway rollout status deploy/auth-proxy --timeout=180s

echo "=== 4) 路由 ==="
kubectl apply -f "$DIR/30-routes-redirect.yaml"
kubectl apply -f "$DIR/31-routes-public.yaml"
kubectl apply -f "$DIR/32-routes-auth.yaml"
kubectl apply -f "$DIR/33-routes-maven-demo.yaml"

echo "=== 5) 等待 Gateway Programmed ==="
for i in $(seq 1 24); do
  s=$(kubectl -n gateway get gateway corp -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null)
  [ "$s" = "True" ] && break
  sleep 5
done
kubectl -n gateway get gateway corp -o custom-columns='NAME:.metadata.name,CLASS:.spec.gatewayClassName,ADDR:.status.addresses[*].value'
kubectl -n gateway get svc corp-istio -o custom-columns='SVC:.metadata.name,EXTERNAL-IP:.status.loadBalancer.ingress[*].ip'

echo "=== 6) 路由清单 ==="
kubectl get httproute -A -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,HOST:.spec.hostnames[0]' 2>/dev/null

echo
echo "完成。回归：bash scripts/gateway/551-verify-gateway-api.sh"