#!/usr/bin/env bash
set -uo pipefail
Q() { kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query?query=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "$1")" \
 | python3 -c '
import sys,json
d=json.load(sys.stdin)
if d.get("status")!="success": print("  ERR",str(d)[:200]); raise SystemExit
for r in d["data"]["result"]:
    m=r["metric"]; print("  ", {k:v for k,v in m.items() if k in ("jenkins_job","result","job")}, "=", r["value"][1])
'; }
echo "=== last_build_result ==="; Q 'default_jenkins_builds_last_build_result'
echo "=== health_score ==="; Q 'default_jenkins_builds_health_score'
echo "=== 最近构建时间 ==="; Q 'default_jenkins_builds_last_build_timestamp'
echo
echo "=== Pod 阶段统计 ==="
kubectl get pods -A --no-headers | awk '{print $4}' | sort | uniq -c
echo "  Completed/Failed Pod 数: $(kubectl get pods -A --field-selector=status.phase=Succeeded --no-headers | wc -l) / $(kubectl get pods -A --field-selector=status.phase=Failed --no-headers | wc -l)"
echo
echo "=== 各命名空间 Pod 数（前 10）==="
kubectl get pods -A --no-headers | awk '{print $1}' | sort | uniq -c | sort -rn | head -10
echo
echo "=== dingtalk-bridge 配置 ==="
kubectl -n monitoring get deploy dingtalk-bridge -o jsonpath='{.spec.template.spec.containers[0].env}' | head -c 600; echo
echo "=== dingtalk-bridge 最近日志 ==="
kubectl -n monitoring logs deploy/dingtalk-bridge --tail=12