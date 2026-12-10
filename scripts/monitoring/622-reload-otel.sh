#!/bin/bash
# 622-reload-otel.sh —— 改完 otel-collector-config / loki-config / prometheus.yml 后的重载三件套
#
# 为什么需要这个脚本：
#   Collector 和 Loki 的配置在容器启动时读取，改 ConfigMap 不会自动生效；
#   Prometheus 的 config 是卷挂载 + --web.enable-lifecycle，改完必须显式 POST /-/reload，
#   而且要等 kubelet 把 ConfigMap 同步进卷（最长约 60s），否则 reload 读到的还是旧内容。
set -uo pipefail
NS=monitoring
DIR="$(dirname "$0")"

echo "=== 1. Collector 配置变化 → 滚动重启 DaemonSet ==="
kubectl -n $NS rollout restart ds/otel-collector
kubectl -n $NS rollout status ds/otel-collector --timeout=150s

echo
echo "=== 2. Loki 配置变化 → 滚动重启 Deployment ==="
kubectl -n $NS rollout restart deploy/loki
kubectl -n $NS rollout status deploy/loki --timeout=150s

echo
echo "=== 3. Prometheus 抓取配置变化 → 等卷同步后热重载 ==="
echo "  等待 60s 卷同步..."
sleep 60
kubectl -n $NS exec deploy/prometheus -c prometheus -- \
  wget -qO- --post-data='' http://localhost:9090/-/reload >/dev/null 2>&1 \
  && echo "  reload 完成" || echo "  [WARN] reload 失败，检查 prometheus.yml"

echo
echo "=== 4. 复验 ==="
bash "$DIR/621-verify-otel.sh"