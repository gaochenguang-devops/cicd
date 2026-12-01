#!/usr/bin/env bash
# 500-deploy-openproject.sh —— 单节点集群部署 OpenProject 社区版（PG + memcached + web/worker/cron）
# 用法（服务器上，仓库根执行）：bash scripts/openproject/500-deploy-openproject.sh
set -euo pipefail

export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
REPO_ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SECRET_FILE=/root/.openproject.env

# ---------- 1. 密钥（只生成一次，重跑复用） ----------
if [ ! -f "$SECRET_FILE" ]; then
  umask 077
  {
    echo "OP_DB_PASS=$(openssl rand -hex 16)"
    echo "OP_ADMIN_PASS=$(openssl rand -hex 8)"
    echo "OP_SECRET_KEY_BASE=$(openssl rand -hex 64)"
  } > "$SECRET_FILE"
  echo "== 已生成密钥：$SECRET_FILE (600)"
else
  echo "== 复用已有密钥：$SECRET_FILE"
fi
set -a; . "$SECRET_FILE"; set +a
export OP_DATABASE_URL="postgres://openproject:${OP_DB_PASS}@openproject-db:5432/openproject?pool=20&encoding=unicode&reconnect=true"

# ---------- 2. 数据目录 ----------
mkdir -p /data/openproject/pg /data/openproject/assets
chmod 700 /data/openproject/pg
echo "== 数据目录 /data/openproject/{pg,assets} 就绪"

cd "$REPO_ROOT"

# ---------- 3. 基础资源 ----------
echo "== [1/4] 命名空间 / 密钥 / 配置 / PV / PVC / Service"
envsubst < manifests/openproject/00-base.yaml | kubectl apply -f -

echo "== [2/4] PostgreSQL 与 memcached"
envsubst < manifests/openproject/10-db-cache.yaml | kubectl apply -f -
kubectl -n openproject rollout status deploy/openproject-db --timeout=300s
kubectl -n openproject rollout status deploy/openproject-cache --timeout=120s

# ---------- 4. 初始化（建表 + seed + 管理员） ----------
echo "== [3/4] 初始化 Job（首次约 3-8 分钟）"
kubectl -n openproject delete job openproject-seed --ignore-not-found
envsubst < manifests/openproject/20-app.yaml | kubectl apply -f -
if ! kubectl -n openproject wait --for=condition=complete job/openproject-seed --timeout=900s; then
  echo "!! seed 未完成，最近日志："
  kubectl -n openproject logs job/openproject-seed --tail=100 || true
  exit 1
fi

# ---------- 5. 应用进程 ----------
echo "== [4/4] web / worker / cron"
kubectl -n openproject rollout status deploy/openproject-web --timeout=600s
kubectl -n openproject rollout status deploy/openproject-worker --timeout=300s
kubectl -n openproject rollout status deploy/openproject-cron --timeout=300s

echo
kubectl -n openproject get pods -o wide
echo
echo "== 管理员：admin / $(grep '^OP_ADMIN_PASS=' "$SECRET_FILE" | cut -d= -f2)"
echo "== 集群内健康检查（期望 200）"
kubectl -n openproject run op-health --rm -i --restart=Never \
  --image=harbor.corp.local/library/postgres:16 -- \
  sh -c 'pg_isready -h openproject-db -U openproject; echo "web=$( (echo > /dev/tcp/openproject-web/80) >/dev/null 2>&1 && echo tcp-ok || echo tcp-fail)"' 2>/dev/null | tail -3