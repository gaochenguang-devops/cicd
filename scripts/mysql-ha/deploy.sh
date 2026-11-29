#!/bin/bash
# 在单机 K8s 上落地 MySQL 双节点高可用（单机验证形态）
# 用法：bash deploy.sh [--skip-build]
set -euo pipefail

BASE=/data/mysql-ha
NS=mysql-ha
SKIP_BUILD=${1:-}

say() { echo -e "\n\033[1;36m==> $*\033[0m"; }

say "1/7 命名空间与宿主目录"
kubectl create ns $NS --dry-run=client -o yaml | kubectl apply -f -
mkdir -p $BASE/bin $BASE/src $BASE/etcd $BASE/mysql-a $BASE/mysql-b $BASE/manifests
chmod 755 $BASE $BASE/bin $BASE/src

say "2/7 凭据（幂等，首次生成后落盘 $BASE/secret.env）"
if [ ! -f $BASE/secret.env ]; then
  umask 077
  cat > $BASE/secret.env <<EOF
ROOT_PASS=$(openssl rand -hex 16)
REPL_PASS=$(openssl rand -hex 16)
HA_PASS=$(openssl rand -hex 16)
ADMIN_TOKEN=$(openssl rand -hex 16)
EOF
fi
# shellcheck disable=SC1090
source $BASE/secret.env
: "${ADMIN_TOKEN:=}"
kubectl -n $NS create secret generic mysql-ha-secret \
  --from-literal=root-password="$ROOT_PASS" \
  --from-literal=repl-password="$REPL_PASS" \
  --from-literal=ha-password="$HA_PASS" \
  --from-literal=admin-token="${ADMIN_TOKEN:-disabled}" \
  --dry-run=client -o yaml | kubectl apply -f -

say "3/7 etcd 三成员"
kubectl apply -f $BASE/manifests/10-etcd.yaml
kubectl -n $NS rollout status deployment/etcd-0 --timeout=240s
kubectl -n $NS rollout status deployment/etcd-1 --timeout=240s
kubectl -n $NS rollout status deployment/etcd-2 --timeout=240s
kubectl -n $NS get pods -l app=etcd -o wide

say "4/7 构建 ha-agent（vet + 单测 + 容器内静态编译，产物 $BASE/bin/ha-agent）"
if [ -n "$SKIP_BUILD" ]; then
  echo "跳过构建"
else
  [ -f $BASE/src/go.mod ] || { echo "缺少 $BASE/src/go.mod（请先同步 src 目录）"; exit 1; }
  [ -f $BASE/src/cmd/ha-agent/main.go ] || { echo "缺少 $BASE/src/cmd/ha-agent/main.go"; exit 1; }
  kubectl -n $NS delete job ha-agent-build --ignore-not-found
  kubectl apply -f $BASE/manifests/40-build-job.yaml
  kubectl -n $NS wait --for=condition=complete job/ha-agent-build --timeout=600s \
    || { kubectl -n $NS logs job/ha-agent-build --tail=80; exit 1; }
  kubectl -n $NS logs job/ha-agent-build --tail=20
  ls -l $BASE/bin/ha-agent
fi

say "5/7 MySQL 双实例 + ha-agent sidecar"
kubectl apply -f $BASE/manifests/20-mysql.yaml
kubectl -n $NS rollout status deployment/mysql-a --timeout=300s
kubectl -n $NS rollout status deployment/mysql-b --timeout=300s

say "6/7 HAProxy 读写双前端"
kubectl apply -f $BASE/manifests/30-haproxy.yaml
kubectl -n $NS rollout status deployment/haproxy --timeout=180s

say "7/7 汇总"
kubectl -n $NS get pods -o wide
kubectl -n $NS get svc
echo
echo "写入入口（单机 VIP 等价）：192.168.200.12:30306"
echo "只读入口：              192.168.200.12:30307"
echo "HAProxy 统计：          http://192.168.200.12:30404/stats"
echo "Agent 端点：            http://<pod-ip>:8080/health/rw  /health/ro  /status /metrics"
