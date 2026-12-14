#!/usr/bin/env bash
# 702-thanos-apply.sh —— Thanos 化改造的落地脚本（服务器上执行）
# 用法：本地 python scripts/secrets/render.py scripts/monitoring/702-thanos-apply.sh --out _th_apply.sh
#       再 --put 到远端执行。前置：manifests/monitoring/3x 已上传到 /tmp/thanos-manifests/
set -euo pipefail

MANIFESTS_DIR="${MANIFESTS_DIR:-/tmp/thanos-manifests}"
export THANOS_S3_USER="__THANOS_S3_USER__"
export THANOS_S3_PASS="__THANOS_S3_PASS__"

log() { printf '\n=== %s ===\n' "$*"; }

log "0. 宿主机数据目录与属主（hostPath 以 root 创建，非 root 容器会 Permission denied）"
mkdir -p /data/thanos/minio /data/thanos/store /data/thanos/compactor
# bitnami minio 镜像默认 UID 1001；thanos 官方镜像默认 nobody(65534)
chown -R 1001:1001 /data/thanos/minio
chown -R 65534:65534 /data/thanos/store /data/thanos/compactor
ls -ld /data/thanos /data/thanos/*

log "1. 磁盘余量（这块盘同时承载 prometheus + thanos 数据）"
df -h /data | tail -1

log "2. 应用 MinIO + objstore CM"
envsubst < "$MANIFESTS_DIR/32-minio.yaml" | kubectl apply -f -
envsubst < "$MANIFESTS_DIR/33-thanos-objstore.yaml" | kubectl apply -f -

log "3. 等 MinIO 就绪（自动建桶 thanos）"
kubectl -n monitoring rollout status deploy/minio --timeout=180s
kubectl -n monitoring get pod -l app=minio -o wide

log "4. 应用改造后的 Prometheus（+sidecar / 2h 固定块 / gRPC 10901）"
envsubst < "$MANIFESTS_DIR/30-prometheus.yaml" | kubectl apply -f -
kubectl -n monitoring rollout status deploy/prometheus --timeout=300s

log "5. 应用 thanos-store / thanos-query / thanos-compactor"
envsubst < "$MANIFESTS_DIR/34-thanos-store.yaml" | kubectl apply -f -
envsubst < "$MANIFESTS_DIR/35-thanos-query.yaml" | kubectl apply -f -
envsubst < "$MANIFESTS_DIR/36-thanos-compactor.yaml" | kubectl apply -f -
kubectl -n monitoring rollout status deploy/thanos-store --timeout=240s
kubectl -n monitoring rollout status deploy/thanos-query --timeout=240s
kubectl -n monitoring rollout status deploy/thanos-compactor --timeout=240s

log "6. 全量状态"
kubectl -n monitoring get deploy,pod,svc | grep -E 'NAME|prometheus|minio|thanos'

log "7. 冒烟：query 的 StoreAPI 邻居"
curl -s http://127.0.0.1:30095/api/v1/stores | python3 -m json.tool | head -60
