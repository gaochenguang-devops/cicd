#!/usr/bin/env bash
# 打发布基线：记录 revision / Rollout hash / 实际运行镜像 digest / 副本数，并打 git tag
# 用法：bash scripts/gitops/baseline.sh            # tag 名自动带日期
#       bash scripts/gitops/baseline.sh v1.2.3     # 自定义 tag 后缀
# 前提：本机有 cicd-demo 仓库工作副本（REPO 环境变量可指定），且能 kubectl
set -euo pipefail
NS=${NS:-argocd}
APP=${APP:-demo-prod}
RO=${RO:-demo-nginx}
NS_APP=${NS_APP:-prod-app}
REPO=${REPO:-$(pwd)}
SUFFIX=${1:-$(date +%Y%m%d-%H%M)}
TAG="prod-baseline-$SUFFIX"

REV=$(kubectl -n "$NS" get app "$APP" -o jsonpath='{.status.sync.revision}')
HASH=$(kubectl -n "$NS_APP" get ro "$RO" -o jsonpath='{.status.currentPodHash}')
PHASE=$(kubectl -n "$NS_APP" get ro "$RO" -o jsonpath='{.status.phase}')
IMGID=$(kubectl -n "$NS_APP" get po -o jsonpath='{.items[0].status.containerStatuses[0].imageID}')
REP=$(kubectl -n "$NS_APP" get ro "$RO" -o jsonpath='{.spec.replicas}')
PODS=$(kubectl -n "$NS_APP" get po --no-headers | wc -l | tr -d ' ')

echo "================ 基线台账（抄进发布记录）================"
echo "时间           $(date '+%Y-%m-%d %H:%M:%S %Z')"
echo "Application    $APP (project $(kubectl -n "$NS" get app "$APP" -o jsonpath='{.spec.project}'))"
echo "git revision   $REV"
echo "Rollout        $RO   phase=$PHASE   replicas=$REP   runningPods=$PODS"
echo "pod-template-hash $HASH"
echo "运行镜像 digest   $IMGID"
echo "syncWindow     $(kubectl -n "$NS" get appproject $(kubectl -n "$NS" get app "$APP" -o jsonpath='{.spec.project}') -o jsonpath='{.spec.syncWindows}')"
echo "========================================================="

cd "$REPO"
git tag -f "$TAG" "$REV"
git push -f origin "refs/tags/$TAG" >/dev/null 2>&1 || echo "!! 推 tag 失败（无远端权限？），本地 tag 已建"
echo "git tag：$TAG -> $REV"

if [[ "$PHASE" != "Healthy" ]]; then
  echo "!! 注意：Rollout 不是 Healthy（$PHASE），此刻不宜作为基线"
  exit 2
fi
echo "OK：基线已锁定。回滚执行：bash scripts/gitops/rollback-to-baseline.sh $TAG"
