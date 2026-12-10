#!/bin/bash
# 805-wire-monitoring.sh —— 把 Istio 指标接进 Prometheus 并挂 Grafana 看板
#
# 关键动作与坑：
#   1. 原有 12 个 job 全是 static_configs，没有 kubernetes_sd → 必须先补 pods 的 list/watch 权限
#   2. 注入了 sidecar 的 Pod 会自动带三个 annotation（enablePrometheusMerge 的效果）：
#        prometheus.io/scrape=true  prometheus.io/port=15020  prometheus.io/path=/stats/prometheus
#      15020 是 merge 端口，同时含应用自身指标和 istio_* 指标；envoy_* 要 15090
#   3. 只靠 prometheus.io/scrape=true 过滤会把 otel-collector（7472）、istiod（15014）也吸进来，
#      它们被访问 /stats/prometheus 会返回 404。必须再加 sidecar.istio.io/status 存在性过滤
#   4. 改完 CM 要 sleep 60 等 kubelet 同步卷，再 POST /-/reload
#   5. 看板 CM 用 kubectl replace，不要 apply（apply 会撞 256KB annotation 上限）
set -uo pipefail
NS=monitoring
DASH_DIR="${DASH_DIR:-/root/istio-dash}"
SRC_JSON="${SRC_JSON:-}"

echo "=== 0. 现状 ==="
kubectl -n $NS get cm prometheus-config -o jsonpath='{.data.prometheus\.yml}' > /tmp/prom.yml
echo "  现有 job 数: $(grep -c 'job_name' /tmp/prom.yml)"
grep 'job_name' /tmp/prom.yml | sed 's/^/    /'

echo
echo "=== 1. 补 Pod 发现权限（没有就会 unable to list pods） ==="
if kubectl auth can-i list pods --as=system:serviceaccount:$NS:prometheus -A 2>/dev/null | grep -q yes; then
  echo "  已有权限，跳过"
else
  kubectl apply -f "$(dirname "$0")/../../manifests/istio/24-prometheus-rbac.yaml" | sed 's/^/  /'
fi

echo
echo "=== 2. 追加两个 job ==="
if grep -q 'job_name: istio-mesh' /tmp/prom.yml; then
  echo "  istio job 已存在，跳过"
else
  cat >> /tmp/prom.yml <<'EOF'

  # ===== Istio 数据面：抓所有注入 sidecar 的 Pod（15020 merge 端口）
  - job_name: istio-mesh
    metrics_path: /stats/prometheus
    kubernetes_sd_configs:
      - role: pod
    relabel_configs:
      - source_labels: [__meta_kubernetes_pod_annotation_prometheus_io_scrape]
        action: keep
        regex: "true"
      # 只留真正注入过 sidecar 的 Pod，否则 otel-collector / istiod 也会被当目标，且必 404
      - source_labels: [__meta_kubernetes_pod_annotation_sidecar_istio_io_status]
        action: keep
        regex: ".+"
      - source_labels: [__meta_kubernetes_pod_annotation_prometheus_io_path]
        action: replace
        target_label: __metrics_path__
        regex: (.+)
      - source_labels: [__address__, __meta_kubernetes_pod_annotation_prometheus_io_port]
        action: replace
        regex: ([^:]+)(?::\d+)?;(\d+)
        replacement: $1:$2
        target_label: __address__
      - source_labels: [__meta_kubernetes_namespace]
        target_label: namespace
      - source_labels: [__meta_kubernetes_pod_name]
        target_label: pod
      - source_labels: [__meta_kubernetes_pod_label_app]
        target_label: app
      - target_label: cluster
        replacement: corp-single-node

  # ===== Istio 控制面：istiod 的 pilot_* 指标
  - job_name: istio-istiod
    metrics_path: /metrics
    static_configs:
      - targets: ['istiod.istio-system.svc:15014']
    relabel_configs:
      - target_label: cluster
        replacement: corp-single-node
EOF
  python3 -c "import yaml;d=yaml.safe_load(open('/tmp/prom.yml'));print('  YAML 校验通过，job 数:',len(d['scrape_configs']))" \
    || { echo "  [FAIL] YAML 不合法，已放弃写入"; exit 1; }
  kubectl -n $NS get cm prometheus-config -o jsonpath='{.data.corp-rules\.yml}' > /tmp/corp-rules.yml
  kubectl -n $NS create cm prometheus-config \
    --from-file=prometheus.yml=/tmp/prom.yml --from-file=corp-rules.yml=/tmp/corp-rules.yml \
    --dry-run=client -o yaml > /tmp/prom-cm.yaml
  kubectl apply -f /tmp/prom-cm.yaml | sed 's/^/  /'
fi

echo
echo "=== 3. 等卷同步并 reload ==="
sleep 60
kubectl -n $NS exec deploy/prometheus -c prometheus -- grep -c job_name /etc/prometheus/prometheus.yml 2>/dev/null | sed 's/^/  容器内 job 数: /'
kubectl -n $NS exec deploy/prometheus -c prometheus -- sh -c 'wget -qO- --post-data="" http://localhost:9090/-/reload' 2>&1 | head -2
sleep 15

echo
echo "=== 4. 抓取结果 ==="
kubectl -n $NS exec deploy/prometheus -c prometheus -- sh -c 'wget -qO- "http://localhost:9090/api/v1/targets?state=active"' 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin)
ts=d['data']['activeTargets']
print('  active: %d  up: %d' % (len(ts), sum(1 for t in ts if t['health']=='up')))
for t in ts:
    if t['labels'].get('job','').startswith('istio'):
        print('   %-12s %-44s %-6s %s' % (t['labels'].get('job'), t['scrapeUrl'][:44].replace('http://',''), t['health'], (t.get('lastError') or '')[:60]))
"
for q in 'count(istio_requests_total)' 'count(pilot_xds)' 'count(istio_agent_cert_expiry_seconds)'; do
  echo -n "  $q = "
  kubectl -n $NS exec deploy/prometheus -c prometheus -- sh -c "wget -qO- 'http://localhost:9090/api/v1/query?query=$q'" 2>/dev/null \
    | python3 -c "import json,sys;r=json.load(sys.stdin)['data']['result'];print(r[0]['value'][1] if r else 0)"
done

echo
echo "=== 5. Grafana 看板 ==="
if [ -n "$SRC_JSON" ] && [ -f "$SRC_JSON" ]; then
  rm -rf "$DASH_DIR"; mkdir -p "$DASH_DIR"
  kubectl -n $NS get cm grafana-dashboards -o json > /tmp/gd_cm.json
  python3 - <<'PY'
import json
d=json.load(open('/tmp/gd_cm.json'))
for k,v in (d.get('data') or {}).items(): open('/root/istio-dash/'+k,'w').write(v)
print('  已导出 %d 个现有看板' % len(d.get('data') or {}))
PY
  cp "$SRC_JSON" "$DASH_DIR/istio-mesh.json"
  kubectl -n $NS create cm grafana-dashboards --from-file="$DASH_DIR"/ --dry-run=client -o yaml > /tmp/gdash_cm.yaml
  kubectl replace -f /tmp/gdash_cm.yaml | sed 's/^/  /'
  echo "  等 Grafana 热加载（必要时 kubectl -n $NS rollout restart deploy/grafana）"
  sleep 25
  PW=$(kubectl -n $NS get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
  kubectl -n $NS exec deploy/grafana -- sh -c "wget -qO- 'http://admin:$PW@localhost:3000/api/search?query=Istio'" 2>/dev/null \
    | python3 -c "
import json,sys
for x in json.load(sys.stdin): print('  ', x['title'], '/', x['uid'])
" 2>/dev/null || echo "  查不到，重启 grafana 再看"
else
  echo "  未指定 SRC_JSON，跳过看板（用法：SRC_JSON=/root/istio-mesh.json bash 805-wire-monitoring.sh）"
fi

echo
echo "=== 完成 ==="