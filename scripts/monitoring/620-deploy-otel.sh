#!/bin/bash
# 620-deploy-otel.sh —— 部署 OpenTelemetry Collector + Loki，并接入现有 Prometheus / Grafana
#
# 幂等：可重复执行。已存在的资源 apply 覆盖，不会重建 PV。
# 前置：manifests/monitoring/ 下的 60/61/30/51 四个文件已上传到 $MANIFEST_DIR
#
# 用法：
#   bash 620-deploy-otel.sh
#   MANIFEST_DIR=/root/otel bash 620-deploy-otel.sh
set -uo pipefail
cd "$(dirname "$0")" 2>/dev/null || true

DIR="${MANIFEST_DIR:-/root/gw-manifests/monitoring}"
NS=monitoring

echo "=== 0. 前置检查 ==="
for f in 60-otel-collector.yaml 61-loki.yaml 30-prometheus.yaml 51-grafana.yaml; do
  if [ ! -f "$DIR/$f" ]; then
    echo "  [FAIL] 缺少 $DIR/$f"
    echo "         请先把 cicd/manifests/monitoring/ 上传到 $DIR"
    exit 1
  fi
done
echo "  清单目录: $DIR"

echo
echo "=== 1. Loki 数据目录 ==="
mkdir -p /data/loki
df -h /data | tail -1

echo
echo "=== 2. 部署 Loki（单体模式） ==="
kubectl apply -f "$DIR/61-loki.yaml"
kubectl -n $NS rollout status deploy/loki --timeout=180s
kubectl -n $NS get pvc loki-data -o custom-columns=NAME:.metadata.name,STATUS:.status.phase,CAPACITY:.spec.resources.requests.storage

echo
echo "=== 3. 部署 OTel Collector（DaemonSet + hostNetwork） ==="
kubectl apply -f "$DIR/60-otel-collector.yaml"
kubectl -n $NS rollout status ds/otel-collector --timeout=180s

echo
echo "=== 4. Prometheus 增加 otel-collector 抓取 job ==="
# 注意：apply 整个 30-prometheus.yaml 会整体覆盖 prometheus-config。
# 历史上出现过“清单比线上旧、apply 冲掉三个 job”的事故，所以先判断线上是否已有 otel job：
# 已有 → 说明配置已就位（可能是上次跑过或人工加过），不再覆盖，只 reload。
if [ "${FORCE_PROM_APPLY:-0}" = "1" ]; then
  echo "  FORCE_PROM_APPLY=1，直接覆盖 prometheus-config"
  kubectl apply -f "$DIR/30-prometheus.yaml"
elif kubectl -n $NS get cm prometheus-config -o jsonpath='{.data.prometheus\.yml}' 2>/dev/null \
     | grep -q 'otel-collector-headless'; then
  echo "  线上已含 otel-collector job，跳过 apply（避免覆盖他人改动）"
  echo "  若改了别的 job（如给所有 job 补 cluster 标签），用 FORCE_PROM_APPLY=1 重跑"
else
  ONLINE_JOBS=$(kubectl -n $NS get cm prometheus-config -o jsonpath='{.data.prometheus\.yml}' 2>/dev/null | grep -c 'job_name')
  LOCAL_JOBS=$(grep -c 'job_name' "$DIR/30-prometheus.yaml")
  echo "  线上 job 数=$ONLINE_JOBS  清单 job 数=$LOCAL_JOBS"
  if [ "$LOCAL_JOBS" -lt "$ONLINE_JOBS" ]; then
    echo "  [FAIL] 清单里的 job 比线上少，说明清单已过时，apply 会冲掉线上配置"
    echo "         请先把线上 prometheus.yml 拉回来更新清单，再重跑"
    exit 1
  fi
  kubectl apply -f "$DIR/30-prometheus.yaml"
fi
echo "  等待 ConfigMap 卷同步（kubelet 最长约 60s，必须等，否则 reload 读到旧配置）..."
sleep 60
if kubectl -n $NS exec deploy/prometheus -c prometheus -- \
     grep -q 'otel-collector-headless' /etc/prometheus/prometheus.yml; then
  echo "  配置已同步"
  kubectl -n $NS exec deploy/prometheus -c prometheus -- \
    wget -qO- --post-data='' http://localhost:9090/-/reload >/dev/null 2>&1 \
    && echo "  Prometheus reload 完成" || echo "  [WARN] reload 失败，检查 prometheus.yml 语法"
else
  echo "  [WARN] 卷里还是旧配置，再等 30s 后手动 reload："
  echo "         kubectl -n $NS exec deploy/prometheus -c prometheus -- wget -qO- --post-data='' http://localhost:9090/-/reload"
fi

echo
echo "=== 5. Grafana 增加 Loki 数据源 ==="
# 51-grafana.yaml 里的 ${GRAFANA_ADMIN_PASS} 由这里替换（脚本经 ssh_exec 渲染后已是真实口令）
GRAFANA_ADMIN_PASS='__GRAFANA_ADMIN_PASS__'
sed "s|\${GRAFANA_ADMIN_PASS}|$GRAFANA_ADMIN_PASS|g" "$DIR/51-grafana.yaml" | kubectl apply -f -
kubectl -n $NS rollout restart deploy/grafana >/dev/null
kubectl -n $NS rollout status deploy/grafana --timeout=180s

echo
echo "=== 6. 看板 ==="
if [ -d "$DIR/dashboards" ]; then
  kubectl -n $NS create configmap grafana-dashboards \
    --from-file="$DIR/dashboards/" --dry-run=client -o yaml > /tmp/grafana-dashboards.yaml
  # 看板 CM 内容可能超过 256KB，kubectl apply 会因 last-applied 注解超限失败，必须用 replace
  if kubectl -n $NS get cm grafana-dashboards >/dev/null 2>&1; then
    kubectl replace -f /tmp/grafana-dashboards.yaml
  else
    kubectl create -f /tmp/grafana-dashboards.yaml
  fi
  echo "  看板已更新，Grafana provider 30s 内自动重扫"
else
  echo "  跳过：$DIR/dashboards 不存在"
fi

echo
echo "=== 7. 状态总览 ==="
kubectl -n $NS get pod -l 'app in (loki,otel-collector,grafana,prometheus)' -o wide

echo
echo "下一步：bash 621-verify-otel.sh（与本脚本同目录）"