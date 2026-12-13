#!/usr/bin/env bash
# 重新构建 api-gateway 镜像（修 OTLP endpoint 写法），推 Harbor 并滚动更新
set -euo pipefail
SRC=/root/otel-sidecar/api-gateway-src
IMG=harbor.corp.local/library/otel-demo-api-gateway:1.0.1

mkdir -p $SRC
echo "== 源码就位"
ls -l $SRC | head -5

cd $SRC
set +e
podman build -t "$IMG" -f Dockerfile . 2>&1 | tail -6
rc=$?
set -e
echo "build rc=$rc"
[ $rc -ne 0 ] && exit 1

echo "== 登录 Harbor 并推送"
echo '__HARBOR_ADMIN_PASS__' | podman login harbor.corp.local -u admin --password-stdin >/dev/null
podman push "$IMG" 2>&1 | tail -3

echo "== 滚动更新"
kubectl -n otel-demo set image deploy/api-gateway api-gateway="$IMG"
kubectl -n otel-demo rollout status deploy/api-gateway --timeout=180s
kubectl -n otel-demo get pod -l app=api-gateway -o wide --no-headers