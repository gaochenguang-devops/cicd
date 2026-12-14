#!/usr/bin/env bash
# 对照实验：去掉 RespectIgnoreDifferences 后 selfHeal 会不会把副本数改回去
set -uo pipefail

echo "=== 对照组：只留 ignoreDifferences，去掉 RespectIgnoreDifferences"
cat > /tmp/norespect.json <<'JSON'
{"spec":{"syncPolicy":{"syncOptions":["CreateNamespace=true","ApplyOutOfSyncOnly=true","PrunePropagationPolicy=foreground"]}}}
JSON
kubectl -n argocd patch applications.argoproj.io maven-helm-dev --type merge --patch-file /tmp/norespect.json >/dev/null
sleep 3
kubectl -n argocd get applications.argoproj.io maven-helm-dev -o jsonpath='syncOptions={.spec.syncPolicy.syncOptions}{"\n"}'

echo "=== 手动扩容到 2"
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=2 >/dev/null
for i in 1 2 3 4 5 6; do
  sleep 15
  echo "  +$((i*15))s replicas=$(kubectl -n maven-gitops-dev get deploy maven-demo-dev -o jsonpath='{.spec.replicas}')  sync=$(kubectl -n argocd get applications.argoproj.io maven-helm-dev -o jsonpath='{.status.sync.status}')"
done

echo "=== 恢复 RespectIgnoreDifferences"
cat > /tmp/respect.json <<'JSON'
{"spec":{"syncPolicy":{"syncOptions":["CreateNamespace=true","ApplyOutOfSyncOnly=true","PrunePropagationPolicy=foreground","RespectIgnoreDifferences=true"]}}}
JSON
kubectl -n argocd patch applications.argoproj.io maven-helm-dev --type merge --patch-file /tmp/respect.json >/dev/null

echo "=== 再扩容到 3，观察 60s"
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=3 >/dev/null
for i in 1 2 3 4; do
  sleep 15
  echo "  +$((i*15))s replicas=$(kubectl -n maven-gitops-dev get deploy maven-demo-dev -o jsonpath='{.spec.replicas}')  sync=$(kubectl -n argocd get applications.argoproj.io maven-helm-dev -o jsonpath='{.status.sync.status}')"
done

echo "=== 收尾回 1"
kubectl -n maven-gitops-dev scale deploy maven-demo-dev --replicas=1 >/dev/null