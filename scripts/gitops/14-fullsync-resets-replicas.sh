#!/usr/bin/env bash
# 第 3 轮：去掉 ApplyOutOfSyncOnly（模拟「全量同步」，例如发新版本时）看副本数会不会被打回
set -uo pipefail
POD=$(kubectl -n argocd get pod -l app.kubernetes.io/name=argocd-server -o jsonpath='{.items[0].metadata.name}')
pkill -f "port-forward.*18081" 2>/dev/null; sleep 1
kubectl -n argocd port-forward "pod/$POD" 18081:8080 >/tmp/pf-argo.log 2>&1 &
PF=$!; sleep 6
TOKEN=$(curl -s -X POST http://127.0.0.1:18081/api/v1/session -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"__ARGOCD_ADMIN_PASS__"}' | python3 -c 'import json,sys;print(json.load(sys.stdin).get("token",""))')
[ -z "$TOKEN" ] && { echo "登录失败"; exit 1; }

replicas() { kubectl -n maven-gitops-dev get deploy maven-demo-dev -o jsonpath='{.spec.replicas}'; }
sync_app() {
  curl -s -X POST "http://127.0.0.1:18081/api/v1/applications/maven-helm-dev/sync" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d '{"prune":false}' -o /tmp/sync.json
  echo "  同步已触发"
}

echo "=== 第 3a 轮：无 ApplyOutOfSyncOnly、无 RespectIgnoreDifferences（全量同步）"
kubectl -n argocd patch applications.argoproj.io maven-helm-dev --type merge \
  -p '{"spec":{"syncPolicy":{"syncOptions":["CreateNamespace=true","PrunePropagationPolicy=foreground"]}}}' >/dev/null
sleep 2
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=2 >/dev/null
echo "  同步前 replicas=$(replicas)"
sleep 3; sync_app; sleep 30
echo "  同步后 replicas=$(replicas)"

echo
echo "=== 第 3b 轮：全量同步 + RespectIgnoreDifferences=true"
kubectl -n argocd patch applications.argoproj.io maven-helm-dev --type merge \
  -p '{"spec":{"syncPolicy":{"syncOptions":["CreateNamespace=true","PrunePropagationPolicy=foreground","RespectIgnoreDifferences=true"]}}}' >/dev/null
sleep 3
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=3 >/dev/null
echo "  同步前 replicas=$(replicas)"
sleep 3; sync_app; sleep 30
echo "  同步后 replicas=$(replicas)"

echo
echo "=== 恢复推荐配置（ApplyOutOfSyncOnly + RespectIgnoreDifferences）"
kubectl -n argocd patch applications.argoproj.io maven-helm-dev --type merge \
  -p '{"spec":{"syncPolicy":{"syncOptions":["CreateNamespace=true","ApplyOutOfSyncOnly=true","PrunePropagationPolicy=foreground","RespectIgnoreDifferences=true"]}}}' >/dev/null
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=1 >/dev/null
sleep 3
echo "  replicas=$(replicas)  $(kubectl -n argocd get applications.argoproj.io maven-helm-dev -o jsonpath='sync={.status.sync.status}')"
kill $PF 2>/dev/null