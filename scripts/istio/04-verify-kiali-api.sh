#!/usr/bin/env bash
# 验收：经网关 + Basic Auth 调 Kiali API
set -uo pipefail
BASE="https://kiali.corp.local"
CURL="curl -sk --resolve kiali.corp.local:443:192.168.200.210 -u monitoring:__GATEWAY_BASIC_PASS__"

echo "=== /api/status"
$CURL "$BASE/api/status" -o /tmp/k.json -w "HTTP %{http_code}\n"
python3 - <<'PY'
import json
d = json.load(open('/tmp/k.json'))
st = d.get('status', {})
print('Kiali 版本   :', st.get('Kiali version'))
print('Istio 版本   :', st.get('istioVersion'))
print('Istio 环境   :', d.get('istioEnvironment', {}).get('environment'))
print('集群         :', [(c.get('name'), c.get('accessible')) for c in st.get('clusters', [])])
for e in d.get('externalServices', []):
    print(f"外部服务     : {e.get('name'):10s} version={e.get('version')} url={e.get('url')}")
wm = d.get('warningMessages') or []
print('警告条数     :', len(wm))
for w in wm:
    print('   -', w.get('type'), '|', w.get('message'))
PY

echo
echo "=== /api/namespaces（网格里有多少命名空间可见）"
$CURL "$BASE/api/namespaces" -o /tmp/n.json -w "HTTP %{http_code}\n"
python3 -c "
import json;d=json.load(open('/tmp/n.json'));print('命名空间数:',len(d));print('示例:',[x['name'] for x in d][:8])"

echo
echo "=== /api/namespaces/test-app/workloads（取真实工作负载）"
$CURL "$BASE/api/namespaces/test-app/workloads" -o /tmp/w.json -w "HTTP %{http_code}\n"
python3 -c "
import json;d=json.load(open('/tmp/w.json'));ws=d.get('workloads',[]);print('工作负载数:',len(ws));print([(w['name'],w['type']) for w in ws][:6])"

echo
echo "=== /api/namespaces/test-app/health（健康度，依赖 Prometheus）"
$CURL "$BASE/api/namespaces/test-app/health" -o /tmp/h.json -w "HTTP %{http_code}\n"
python3 -c "
import json;d=json.load(open('/tmp/h.json'));print('健康状态:',d.get('appHealth',{}).get('status'),'| 请求错误率:',d.get('requests',{}).get('errorRatio'),'| 每分钟请求:',d.get('requests',{}).get('requestRate'))"