#!/bin/bash
# 621-verify-otel.sh —— OpenTelemetry 可观测链路全量验收
#
# 检查项：
#   1. 工作负载与存储
#   2. Collector 自曝指标条数（预期 > 1000）
#   3. Prometheus 是否成功抓到 otel-collector（预期 health=up）
#   4. 节点/Pod 指标是否入库
#   5. Loki 是否收到各命名空间日志
#   6. Grafana 数据源与看板
set -uo pipefail
NS=monitoring

echo "=== 0. 时钟（数据没错但看板空，八成是这里） ==="
REAL=$(curl -sI --max-time 5 http://www.baidu.com 2>/dev/null | grep -i '^date:' | head -1 | sed 's/^[Dd]ate: //' | tr -d '\r')
LOCAL_TS=$(date -u +%s)
if [ -n "$REAL" ]; then
  REAL_TS=$(date -u -d "$REAL" +%s 2>/dev/null)
  DIFF=$((LOCAL_TS - REAL_TS))
  ABS=${DIFF#-}
  echo "  本机 UTC: $(date -u '+%F %T')"
  echo "  外网 UTC: $(date -u -d "$REAL" '+%F %T')"
  echo "  偏差    : ${DIFF}s"
  if [ "$ABS" -gt 60 ]; then
    echo "  [FAIL] 偏差超过 60s！指标/日志会打上错误时间戳，Grafana 按真实时间查就是空"
    echo "         修复: chronyc makestep && hwclock --systohc"
  else
    echo "  OK"
  fi
else
  echo "  [SKIP] 取不到外网时间，跳过"
fi

echo
echo "=== 1. 工作负载 ==="
kubectl -n $NS get pod -l 'app in (loki,otel-collector)' -o wide
kubectl -n $NS get pvc loki-data -o custom-columns=NAME:.metadata.name,STATUS:.status.phase,CAPACITY:.spec.resources.requests.storage
echo "--- hostPath 实际占用 ---"
du -sh /data/loki 2>/dev/null || echo "  /data/loki 不存在"

echo
echo "=== 2. Collector 自曝指标 ==="
CNT=$(kubectl -n $NS exec deploy/prometheus -c prometheus -- \
  wget -qO- http://otel-collector-headless.$NS.svc.cluster.local:8889/metrics 2>/dev/null | grep -vc '^#')
echo "  暴露序列数: ${CNT:-0}  (正常应 > 1000；为 0 说明 Collector 没起来或配置报错)"
echo "  指标族数量:"
kubectl -n $NS exec deploy/prometheus -c prometheus -- \
  wget -qO- http://otel-collector-headless.$NS.svc.cluster.local:8889/metrics 2>/dev/null \
  | grep -c '^# TYPE' | sed 's/^/    /'

echo
echo "=== 3. Prometheus 抓取状态 ==="
kubectl -n $NS exec deploy/prometheus -c prometheus -- \
  wget -qO- 'http://localhost:9090/api/v1/targets' 2>/dev/null \
  | python3 -c "
import json,sys
hit=False
for t in json.load(sys.stdin)['data']['activeTargets']:
    if t['labels'].get('job')=='otel-collector':
        hit=True
        print('  %-42s health=%-8s %s' % (t['scrapeUrl'], t['health'], t.get('lastError') or '-'))
if not hit: print('  [FAIL] 没有 otel-collector 这个 target，检查 prometheus.yml 是否 reload')
"

echo
echo "=== 4. 指标入库抽样 ==="
q() {
  kubectl -n $NS exec deploy/prometheus -c prometheus -- \
    wget -qO- "http://localhost:9090/api/v1/query?query=$1" 2>/dev/null \
    | python3 -c "
import json,sys
r=json.load(sys.stdin)['data']['result']
print('    %s' % (r[0]['value'][1] if r else '0'))
" 2>/dev/null || echo "    查询失败"
}
echo -n "  节点 CPU 时间序列数:"; q 'count(system_cpu_time_seconds_total)'
echo -n "  Pod CPU 时间序列数:  "; q 'count(k8s_pod_cpu_time_seconds_total)'
echo -n "  Pod 内存序列数:      "; q 'count(k8s_pod_memory_working_set_bytes)'
echo -n "  网络接口序列数:      "; q 'count(system_network_io_bytes_total)'

echo
echo "--- 根分区使用率 ---"
kubectl -n $NS exec deploy/prometheus -c prometheus -- \
  wget -qO- --post-data="query=$(python3 -c "import urllib.parse;print(urllib.parse.quote_plus('100 * sum without (state) (system_filesystem_usage_bytes{state=\"used\",mountpoint=\"/\"}) / sum without (state) (system_filesystem_usage_bytes{state=~\"used|free\",mountpoint=\"/\"})'))")" \
  http://localhost:9090/api/v1/query 2>/dev/null \
  | python3 -c "
import json,sys
r=json.load(sys.stdin).get('data',{}).get('result',[])
print('    %.1f%%' % float(r[0]['value'][1]) if r else '    无数据')
" 2>/dev/null || echo "    查询失败"

echo
echo "=== 5. Loki 日志 ==="
echo "  已建索引的命名空间:"
kubectl -n $NS exec deploy/prometheus -c prometheus -- \
  wget -qO- 'http://loki.'$NS'.svc.cluster.local:3100/loki/api/v1/label/k8s_namespace_name/values' 2>/dev/null \
  | python3 -c "
import json,sys
d=json.load(sys.stdin).get('data',[])
print('    ' + ', '.join(d) if d else '    [FAIL] 没有日志')
"
echo "  最近 5 分钟日志条数（按命名空间）:"
NOW=$(date +%s); START=$((NOW-300))
kubectl -n $NS exec deploy/prometheus -c prometheus -- \
  wget -qO- "http://loki.$NS.svc.cluster.local:3100/loki/api/v1/query_range?query=$(python3 -c "import urllib.parse;print(urllib.parse.quote('sum by (k8s_namespace_name) (count_over_time({k8s_namespace_name=~\".+\"}[5m]))',safe=''))")&start=${START}000000000&end=${NOW}000000000&step=60" 2>/dev/null \
  | python3 -c "
import json,sys
r=json.load(sys.stdin).get('data',{}).get('result',[])
for x in sorted(r,key=lambda i:-float(i['values'][-1][1]))[:8]:
    print('    %-16s %s' % (x['metric'].get('k8s_namespace_name'), x['values'][-1][1]))
print('    共 %d 个命名空间' % len(r))
"

echo
echo "=== 6. Grafana ==="
AUTH=$(printf 'admin:__GRAFANA_ADMIN_PASS__' | base64 -w0)
echo "  数据源:"
kubectl -n $NS exec deploy/grafana -- \
  wget -qO- --header="Authorization: Basic $AUTH" 'http://localhost:3000/api/datasources' 2>/dev/null \
  | python3 -c "
import json,sys
for d in json.load(sys.stdin): print('    %-12s %-12s %s' % (d['name'],d['type'],d['uid']))
" 2>/dev/null || echo "    查询失败"
echo "  看板:"
kubectl -n $NS exec deploy/grafana -- \
  wget -qO- --header="Authorization: Basic $AUTH" 'http://localhost:3000/api/search?query=OpenTelemetry' 2>/dev/null \
  | python3 -c "
import json,sys
for d in json.load(sys.stdin): print('    %s  ->  /d/%s' % (d['title'], d['uid']))
" 2>/dev/null || echo "    查询失败"

echo
echo "访问入口：https://grafana.corp.local  →  目录「Corp / 官方看板」→「OpenTelemetry / 基础设施」"