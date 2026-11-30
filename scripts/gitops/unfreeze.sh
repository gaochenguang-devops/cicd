#!/usr/bin/env bash
# 解冻 / 临时放行
# 用法：
#   bash scripts/gitops/unfreeze.sh              # 解冻，恢复"只能人工 sync"
#   bash scripts/gitops/unfreeze.sh --emergency  # 只放行一次（放行后请立刻再跑一次冻结）
set -euo pipefail
NS=${NS:-argocd}
PROJ=${PROJ:-plat-prod}

kubectl -n "$NS" patch appproject "$PROJ" --type=json \
  -p '[{"op":"replace","path":"/spec/syncWindows/0/manualSync","value":true}]' >/dev/null

echo ">>> 当前窗口："
kubectl -n "$NS" get appproject "$PROJ" -o jsonpath='{.spec.syncWindows}{"\n"}'

if [[ "${1:-}" == "--emergency" ]]; then
  echo "已临时放行一次。请立即执行：bash scripts/gitops/freeze.sh 重新冻结。"
else
  echo "OK：解冻完成，恢复常态（仍不允许自动同步，只能人工 sync）。"
fi
