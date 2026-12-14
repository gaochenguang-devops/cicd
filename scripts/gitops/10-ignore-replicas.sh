#!/usr/bin/env bash
# 给 ArgoCD Application 加「忽略副本数」+ RespectIgnoreDifferences，并实测 selfHeal 不会把 replicas 改回去
set -uo pipefail

APPS="maven-helm-dev maven-helm-test"

for a in $APPS; do
  echo "=== patch $a"
  cat > /tmp/patch-$a.json <<'JSON'
{
  "spec": {
    "ignoreDifferences": [
      {"group": "apps", "kind": "Deployment",  "jsonPointers": ["/spec/replicas"]},
      {"group": "apps", "kind": "StatefulSet", "jsonPointers": ["/spec/replicas"]},
      {"group": "apps", "kind": "ReplicaSet",  "jsonPointers": ["/spec/replicas"]}
    ],
    "syncPolicy": {
      "syncOptions": [
        "CreateNamespace=true",
        "ApplyOutOfSyncOnly=true",
        "PrunePropagationPolicy=foreground",
        "RespectIgnoreDifferences=true"
      ]
    }
  }
}
JSON
  kubectl -n argocd patch applications.argoproj.io "$a" --type merge --patch-file /tmp/patch-$a.json
done

echo
echo "=== 确认写入"
for a in $APPS; do
  kubectl -n argocd get applications.argoproj.io "$a" \
    -o jsonpath='{.metadata.name}{"  ignoreDifferences="}{.spec.ignoreDifferences[*].kind}{"  syncOptions="}{.spec.syncPolicy.syncOptions}{"\n"}'
done

echo
echo "=== 实验：把 maven-gitops-dev 的副本数手动改成 3（模拟 HPA 扩容）"
kubectl -n maven-gitops-dev scale deploy maven-demo --replicas=3
sleep 6
echo "实际副本数: $(kubectl -n maven-gitops-dev get deploy maven-demo -o jsonpath='{.spec.replicas}')"
echo "等 ArgoCD 自愈窗口（约 60s）..."
sleep 60
echo "60s 后实际副本数: $(kubectl -n maven-gitops-dev get deploy maven-demo -o jsonpath='{.spec.replicas}')"
kubectl -n argocd get applications.argoproj.io maven-helm-dev \
  -o jsonpath='应用状态: sync={.status.sync.status} health={.status.health.status}{"\n"}'

echo
echo "=== 收尾：恢复成 Git 里的值 1"
kubectl -n maven-gitops-dev scale deploy maven-demo --replicas=1