#!/bin/bash
# 623-diagnose-no-data.sh —— Grafana 看板空/没数据 时的六层排查
#
# 按"从下往上"的顺序查，每层都会给出结论，不用自己猜：
#   0 时钟 → 1 数据源 → 2 target → 3 指标是否存在 → 4 标签/变量 → 5 看板查询
#
# 用法：bash 623-diagnose-no-data.sh
set -uo pipefail
NS=monitoring

echo "############ 0. 时钟（最常见的元凶） ############"
REAL=$(curl -sI --max-time 5 http://www.baidu.com 2>/dev/null | grep -i '^date:' | head -1 | sed 's/^[Dd]ate: //' | tr -d '\r')
if [ -n "$REAL" ]; then
  L=$(date -u +%s); R=$(date -u -d "$REAL" +%s); D=$((L - R)); A=${D#-}
  echo "  本机 UTC: $(date -u '+%F %T')   外网 UTC: $(date -u -d "$REAL" '+%F %T')"
  echo "  偏差: ${D}s"
  [ "$A" -gt 60 ] && echo "  >>> 结论：时钟错了。所有数据时间戳都偏移，Grafana 按真实时间查必然为空。" \
    && echo "  >>> 修复：chronyc makestep && hwclock --systohc" || echo "  OK"
else
  echo "  [SKIP] 取不到外网时间"
fi
echo "  chrony: $(chronyc tracking 2>/dev/null | grep 'System time' | tr -s ' ')"

echo
echo "############ 1. 数据源连通性 ############"
AUTH=$(printf 'admin:__GRAFANA_ADMIN_PASS__' | base64 -w0)
G=http://localhost:3000
for uid in prom-main loki-main; do
  echo -n "  $uid: "
  kubectl -n $NS exec deploy/grafana -- wget -qO- --header="Authorization: Basic $AUTH" "$G/api/datasources/uid/$uid/health" 2>/dev/null | head -c 160
  echo
done

echo
echo "############ 2. 抓取 target ############"
kubectl -n $NS exec deploy/prometheus -c prometheus -- wget -qO- 'http://localhost:9090/api/v1/targets?state=active' 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin)['data']['activeTargets']
up=[t for t in d if t['health']=='up']
print('  total=%d up=%d' % (len(d),len(up)))
for t in d:
    if t['health']!='up':
        print('   DOWN %-30s %s' % (t['labels'].get('job'), (t.get('lastError') or '-')[:60]))
"

echo
echo "############ 3. 指标是否存在 + 时间戳是否落在最近 5 分钟 ############"
kubectl -n $NS exec deploy/prometheus -c prometheus -- wget -qO- 'http://localhost:9090/api/v1/query?query=count(system_cpu_time_seconds_total)' 2>/dev/null | python3 -c "
import json,sys,datetime
r=json.load(sys.stdin)['data']['result']
if r:
    ts=float(r[0]['value'][0]); age=int(datetime.datetime.now(datetime.UTC).timestamp()-ts)
    print('  序列数=%s  最新样本 %s UTC  距今 %ds' % (r[0]['value'][1], datetime.datetime.utcfromtimestamp(ts).strftime('%F %T'), age))
    print('  >>> 若距今 > 300s，说明采集停了或时钟有问题')
else:
    print('  空 —— 指标本身不存在，查 Collector')
" 2>/dev/null

echo
echo "############ 4. 标签与看板变量 ############"
echo "  cluster 标签取值:"
kubectl -n $NS exec deploy/prometheus -c prometheus -- wget -qO- 'http://localhost:9090/api/v1/label/cluster/values' 2>/dev/null | sed 's/^/    /'
echo "  job 变量（按 cluster 过滤，官方看板用它）:"
for cl in corp-single-node ISPN; do
  echo -n "    cluster=$cl -> "
  kubectl -n $NS exec deploy/prometheus -c prometheus -- wget -qO- \
    "http://localhost:9090/api/v1/label/job/values?match%5B%5D=node_cpu_seconds_total%7Bcluster%3D%22$cl%22%7D" 2>/dev/null
  echo
done
echo "  >>> 变量为空 → 该看板所有面板会拼出 job=\"()\" 之类的不可能条件，图必空"

echo
echo "############ 5. 看板查询实测（otel 看板 5 个面板） ############"
chk(){ echo -n "  $1: "; kubectl -n $NS exec deploy/prometheus -c prometheus -- wget -qO- "http://localhost:9090/api/v1/query?query=$2" 2>/dev/null | python3 -c "
import json,sys
r=json.load(sys.stdin)['data']['result']
if len(r)==1: print('%.2f' % float(r[0]['value'][1]))
elif r: print('序列=%d' % len(r))
else: print('空 <<< 这条面板显示不出来')
"; }
chk 节点CPU '100%20*%20(1%20-%20sum(rate(system_cpu_time_seconds_total%7Bstate%3D%22idle%22%7D%5B5m%5D))%20/%20sum(rate(system_cpu_time_seconds_total%5B5m%5D)))'
chk 节点内存 '100%20*%20k8s_node_memory_usage_bytes%20/%20(k8s_node_memory_usage_bytes%20%2B%20k8s_node_memory_available_bytes)'
chk 根分区 '100%20*%20sum%20without%20(state)%20(system_filesystem_usage_bytes%7Bstate%3D%22used%22%2Cmountpoint%3D%22%2F%22%7D)%20/%20sum%20without%20(state)%20(system_filesystem_usage_bytes%7Bstate%3D~%22used%7Cfree%22%2Cmountpoint%3D%22%2F%22%7D)'
chk PodCPU 'topk(10%2C%20sum%20by%20(k8s_namespace_name%2C%20k8s_pod_name)%20(rate(k8s_pod_cpu_time_seconds_total%5B5m%5D)))'
chk PodMem 'topk(10%2C%20sum%20by%20(k8s_namespace_name%2C%20k8s_pod_name)%20(k8s_pod_memory_working_set_bytes))'

echo
echo "############ 6. Loki 侧 ############"
echo -n "  5 分钟日志总量: "
NOW=$(date -u +%s); ST=$((NOW-300))
Q=$(python3 -c "import urllib.parse;print(urllib.parse.quote('sum(count_over_time({k8s_namespace_name=~\".+\"}[5m]))',safe=''))")
kubectl -n $NS exec deploy/prometheus -c prometheus -- wget -qO- \
  "http://loki.$NS.svc.cluster.local:3100/loki/api/v1/query_range?query=$Q&start=${ST}000000000&end=${NOW}000000000&step=60" 2>/dev/null \
| python3 -c "
import json,sys
r=json.load(sys.stdin).get('data',{}).get('result',[])
print('%s 条' % (r[0]['values'][-1][1] if r and r[0]['values'] else '0'))
"

echo
echo "提示：浏览器侧若还空，先 Ctrl+F5 强制刷新；时间跳变后旧会话会失效，重新登录一次即可。"
echo "      若只有某一个看板空，看第 4 层它的变量定义，多半是 cluster/job 这类变量取不到值。"