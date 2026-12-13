#!/usr/bin/env bash
# 关键对照实验：一次「真实同步」发生后，RespectIgnoreDifferences 决定副本数会不会被打回 Git 值
# 用法：先 kubectl port-forward pod/argocd-server 18081:8080（纯 HTTP）
set -uo pipefail

POD=$(kubectl -n argocd get pod -l app.kubernetes.io/name=argocd-server -o jsonpath='{.items[0].metadata.name}')
pkill -f "port-forward.*18081" 2>/dev/null
sleep 1
kubectl -n argocd port-forward "pod/$POD" 18081:8080 >/tmp/pf-argo.log 2>&1 &
PF=$!
sleep 6

TOKEN=$(curl -s -X POST http://127.0.0.1:18081/api/v1/session -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"__ARGOCD_ADMIN_PASS__"}' \
  | python3 -c 'import json,sys;print(json.load(sys.stdin).get("token",""))')
[ -z "$TOKEN" ] && { echo "登录失败"; kill $PF; exit 1; }
echo "登录成功"

sync_app() {
  curl -s -X POST "http://127.0.0.1:18081/api/v1/applications/maven-helm-dev/sync" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d '{"prune":false}' -o /tmp/sync.json
  python3 -c 'import json;d=json.load(open("/tmp/sync.json"));print("  同步响应:", d.get("phase") or d.get("message") or d)' 2>/dev/null
}

replicas() { kubectl -n maven-gitops-dev get deploy maven-demo-dev -o jsonpath='{.spec.replicas}'; }

echo
echo "=== 第 1 轮：只 ignoreDifferences，没有 RespectIgnoreDifferences"
kubectl -n argocd patch applications.argoproj.io maven-helm-dev --type merge \
  -p '{"spec":{"syncPolicy":{"syncOptions":["CreateNamespace=true","ApplyOutOfSyncOnly=true","PrunePropagationPolicy=foreground"]}}}' >/dev/null
sleep 2
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=2 >/dev/null
echo "  同步前 replicas=$(replicas)"
sleep 3
sync_app
sleep 30
echo "  同步后 replicas=$(replicas)"

echo
echo "=== 第 2 轮：加上 RespectIgnoreDifferences=true"
kubectl -n argocd patch applications.argoproj.io maven-helm-dev --type merge \
  -p '{"spec":{"syncPolicy":{"syncOptions":["CreateNamespace=true","ApplyOutOfSyncOnly=true","PrunePropagationPolicy=foreground","RespectIgnoreDifferences=true"]}}}' >/dev/null
sleep 3
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=3 >/dev/null
echo "  同步前 replicas=$(replicas)"
sleep 3
sync_app
sleep 30
echo "  同步后 replicas=$(replicas)"

echo
echo "=== 收尾"
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=1 >/dev/null
sleep 3
kubectl -n argocd get applications.argoproj.io maven-helm-dev -o jsonpath='状态: sync={.status.sync.status} health={.status.health.status}{"\n"}'
kill $PF 2>/dev/null