#!/bin/bash
# 600-deploy-nexus.sh —— 一键部署 Nexus 3 到单节点集群（幂等，可重跑）
#   用法： NEXUS_IMAGE=192.168.200.12:30090/library/nexus3:3.7x.y bash 600-deploy-nexus.sh
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANI="${MANIFEST_DIR:-$DIR/../../manifests/nexus}"
IMAGE="${NEXUS_IMAGE:?需要 NEXUS_IMAGE，例如 192.168.200.12:30090/library/nexus3:3.75.1}"

command -v envsubst >/dev/null || { echo "缺 envsubst（dnf install -y gettext）"; exit 1; }

echo "== 1/4 宿主目录（容器内 uid=200）"
mkdir -p /data/nexus
chown -R 200:200 /data/nexus

echo "== 2/4 Namespace / PV / PVC / Service"
kubectl apply -f "$MANI/00-base.yaml"

echo "== 3/4 Deployment（镜像 $IMAGE）"
export NEXUS_IMAGE="$IMAGE"
envsubst '${NEXUS_IMAGE}' < "$MANI/10-deploy.yaml" | kubectl apply -f -

echo "== 4/4 等待就绪（首次启动要建库，约 1~2 分钟）"
kubectl -n nexus rollout status deploy/nexus --timeout=420s

kubectl -n nexus get pods,svc,pvc
IP=$(kubectl -n nexus get svc nexus -o jsonpath='{.spec.clusterIP}')
echo "ClusterIP = $IP:8081"
