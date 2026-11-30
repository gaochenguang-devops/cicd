#!/usr/bin/env bash
# 一屏看全：冻结状态 + 应用/灰度/副本 + 最近事件
set -uo pipefail
NS=${NS:-argocd}
NS_APP=${NS_APP:-prod-app}

echo "===== 冻结状态 ====="
kubectl -n "$NS" get appproject plat-prod -o jsonpath='{"plat-prod windows: "}{.spec.syncWindows}{"\n"}'
kubectl -n "$NS" get appproject plat-prod -o jsonpath='{"  判定: manualSync="}{.spec.syncWindows[0].manualSync}{" -> 0=false(已冻结) 1=true(可人工发)\n"}'

echo "===== 应用 ====="
kubectl -n "$NS" get app demo-prod -o custom-columns=SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision

echo "===== 灰度 ====="
kubectl -n "$NS_APP" get ro demo-nginx -o custom-columns=PHASE:.status.phase,STEP:.status.currentStepIndex,HASH:.status.currentPodHash,ABORT:.status.abort 2>/dev/null
kubectl -n "$NS_APP" get ro demo-nginx -o jsonpath='{"  message: "}{.status.message}{"   pause: "}{.status.pauseConditions}{"\n"}'

echo "===== 副本 ====="
kubectl -n "$NS_APP" get po -o wide 2>/dev/null

echo "===== 最近 10 分钟事件 ====="
kubectl -n "$NS_APP" get events --sort-by=.lastTimestamp 2>/dev/null | tail -6
