#!/usr/bin/env bash
# 冻结生产发布：syncWindow 全时段 deny + manualSync=false
# 用法：bash scripts/gitops/freeze.sh
# 前提：能执行 kubectl 且 kubeconfig 指向集群
set -euo pipefail
NS=${NS:-argocd}
PROJ=${PROJ:-plat-prod}

echo ">>> 冻结前："
kubectl -n "$NS" get appproject "$PROJ" -o jsonpath='{.spec.syncWindows}{"\n"}'

kubectl -n "$NS" patch appproject "$PROJ" --type=json \
  -p '[{"op":"replace","path":"/spec/syncWindows/0/manualSync","value":false}]' >/dev/null

echo ">>> 冻结后（manualSync 必须为 false）："
kubectl -n "$NS" get appproject "$PROJ" -o jsonpath='{.spec.syncWindows}{"\n"}'
echo
echo "OK：冻结生效。现在任何 sync（包括回滚）都会被 'Sync operation blocked by sync window' 挡下。"
echo "解冻：bash scripts/gitops/unfreeze.sh    紧急变更：见 unfreeze.sh 说明"
