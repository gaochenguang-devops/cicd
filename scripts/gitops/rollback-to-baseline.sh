#!/usr/bin/env bash
# 回到基线（幂等，冻结期会自动走"临时放行"）
# 用法：bash scripts/gitops/rollback-to-baseline.sh prod-baseline-20261130-1400
#       bash scripts/gitops/rollback-to-baseline.sh --latest
# 说明：只回滚 overlays/prod 目录；用 git checkout tag 保证清单与环境一致。
set -euo pipefail
NS=${NS:-argocd}
APP=${APP:-demo-prod}
PROJ=${PROJ:-plat-prod}
NS_APP=${NS_APP:-prod-app}
REPO=${REPO:-$(pwd)}
TARGET=${1:-}

if [[ -z "$TARGET" ]]; then
  echo "用法：$0 <tag> | --latest"; exit 1
fi
cd "$REPO"
if [[ "$TARGET" == "--latest" ]]; then
  TARGET=$(git tag -l 'prod-baseline-*' | sort | tail -1)
fi
git rev-parse "$TARGET" >/dev/null || { echo "找不到 tag $TARGET"; exit 1; }
echo ">>> 目标基线：$TARGET ($(git rev-parse --short "$TARGET"))"

git checkout "$TARGET" -- manifests/kustomize/overlays/prod
git add -A
git -c user.name=gitops-bot -c user.email=deploy@corp.local commit -q -m "rollback(prod): return to $TARGET" || echo "（清单无变化，跳过提交）"
git push -q origin HEAD:main
echo ">>> main 已指向回滚内容：$(git rev-parse --short HEAD)"

WIN=$(kubectl -n "$NS" get appproject "$PROJ" -o jsonpath='{.spec.syncWindows[0].manualSync}')
if [[ "$WIN" != "true" ]]; then
  echo ">>> 当前处于冻结（manualSync=false），临时放行"
  bash "$(dirname "$0")/unfreeze.sh" --emergency
fi

echo ">>> 触发一次人工 sync（模拟 release manager 点击）"
kubectl -n "$NS" annotate app "$APP" argocd.argoproj.io/refresh=hard --overwrite >/dev/null
kubectl -n "$NS" patch app "$APP" --type=merge \
  -p '{"operation":{"initiatedBy":{"username":"release-manager(rollback)"},"sync":{"revision":"main","prune":false}}}' >/dev/null
sleep 20
kubectl -n "$NS" get app "$APP" -o jsonpath='sync={.status.sync.status} health={.status.health.status}{"\n"}'
kubectl -n "$NS_APP" get ro demo-nginx -o jsonpath='rollout phase={.status.phase} hash={.status.currentPodHash}{"\n"}'
echo
echo ">>> 如果 phase=Paused：说明回滚也要过灰度闸口，执行 Promote："
echo "    kubectl -n $NS_APP patch rollout demo-nginx --type=json -p '[{\"op\":\"replace\",\"path\":\"/spec/strategy/canary/steps\",\"value\":[]}]'"
echo ">>> 回滚验收通过后，别忘了重新冻结：bash scripts/gitops/freeze.sh"
