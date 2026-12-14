#!/usr/bin/env bash
set -uo pipefail
echo "=== prometheus-config 的 key ==="
kubectl -n monitoring get cm prometheus-config -o jsonpath='{range $k,$v := .data}{$k}{"\n"}{end}'
echo
echo "=== 宿主机 8095 / aiops ==="
ss -lntp 2>/dev/null | grep -E ':8095|:8096' || echo "  8095 无监听"
echo
echo "=== dingtalk-bridge Pod（企业微信通道 2026-12-14 已下线） ==="
kubectl -n monitoring get pods | grep -E "bridge|alertmanager" || true
echo
echo "=== 关键指标现值 ==="
for q in \
 'sum(kube_pod_info)' \
 'count(ALERTS{alertstate="firing"})' \
 'jenkins_builds_last_build_result{job="jenkins"}' \
 'jenkins_job_health_score{job="jenkins"}' \
 'probe_success{job="blackbox-http"}' ; do
  echo "--- $q"
  kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query?query=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "$q")" \
   | python3 -c '
import sys,json
d=json.load(sys.stdin)
if d.get("status")!="success": print("  ERR",d); raise SystemExit
for r in d["data"]["result"]:
    m=r["metric"]; print("  ", m.get("instance") or m.get("pod") or "", m.get("job",""), "=", r["value"][1])
'
done