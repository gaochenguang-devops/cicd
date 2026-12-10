#!/bin/bash
# 804-verify-mesh.sh —— 服务网格全量验收（12 项）
#
# 用法：bash 804-verify-mesh.sh [命名空间]   # 默认 dev-app
set -uo pipefail
NS="${1:-dev-app}"
APP="${APP:-maven-demo}"
FAIL=0
ok()   { echo "  [OK]   $*"; }
bad()  { echo "  [FAIL] $*"; FAIL=$((FAIL+1)); }
info() { echo "  [INFO] $*"; }

echo "=== 0. 控制面 ==="
kubectl -n istio-system get pods -o wide | sed 's/^/  /'
ICPOD=$(kubectl -n istio-system get pod -l app=istiod -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
[ -n "$ICPOD" ] && ok "istiod 存在: $ICPOD" || bad "istiod 不存在"
istioctl version 2>/dev/null | sed 's/^/  /'
CV=$(istioctl version --remote=false 2>/dev/null | head -1)
SV=$(kubectl -n istio-system get pod -l app=istiod -o jsonpath='{.items[0].spec.containers[?(@.name=="discovery")].image}' 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
info "istioctl $CV / istiod $SV（两者必须一致，否则配置注入会报版本不匹配）"

echo
echo "=== 1. 网关 VIP ==="
VIP=$(kubectl -n istio-system get svc istio-ingressgateway -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
[ -n "$VIP" ] && ok "ingressgateway VIP = $VIP" || bad "VIP 未分配（检查 MetalLB 地址池）"

echo
echo "=== 2. sidecar 注入覆盖率 ==="
kubectl -n "$NS" get pod -o json 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin)
tot=0; inj=0
for p in d['items']:
    names=[c['name'] for c in p['spec']['containers']]
    if p['status'].get('phase') not in ('Running','Pending'): continue
    tot+=1
    has='istio-proxy' in names
    inj+= 1 if has else 0
    print('  %-42s %-9s %s' % (p['metadata']['name'], p['status'].get('phase'), 'sidecar' if has else '无 sidecar'))
print()
print('  注入率: %d/%d' % (inj, tot))
sys.exit(0 if inj>0 else 1)
" || bad "没有任何 Pod 注入 sidecar"
echo "  说明：打标签前就已运行的 Pod 不会自动补 sidecar（demo-nginx 属于这种），属预期"

echo
echo "=== 3. 证书签发 ==="
POD=$(kubectl -n "$NS" get pod -l app="$APP" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
istioctl proxy-config secret "$POD" -n "$NS" 2>/dev/null | sed 's/^/  /'
if istioctl proxy-config secret "$POD" -n "$NS" 2>/dev/null | grep -q 'ACTIVE'; then
  ok "工作负载证书 ACTIVE"
else
  bad "证书不是 ACTIVE（检查 istiod 到 15012 的连通、SDS）"
fi

echo
echo "=== 4. 代理配置同步 ==="
istioctl proxy-status 2>/dev/null | sed 's/^/  /'
STALE=$(istioctl proxy-status 2>/dev/null | grep -c 'STALE' || true)
[ "$STALE" = "0" ] && ok "无 STALE 代理" || bad "有 $STALE 个代理配置过期"

echo
echo "=== 5. 注入质量检查 ==="
istioctl analyze -n "$NS" 2>&1 | tail -8 | sed 's/^/  /'

echo
echo "=== 6. mTLS 模式 ==="
istioctl x describe pod "$POD" -n "$NS" 2>/dev/null | grep -A2 'Effective PeerAuthentication' | sed 's/^/  /'

echo
echo "=== 7. 应用可用性（mesh 内） ==="
if kubectl -n "$NS" get pod nettest >/dev/null 2>&1; then
  OUT=$(kubectl -n "$NS" exec nettest -c nettest -- wget -qO- -T 8 "http://$APP.$NS:8080/" 2>&1 | head -c 120)
  echo "  nettest → $APP: $OUT"
  case "$OUT" in *'"app"'*) ok "mesh 内调用正常" ;; *) bad "mesh 内调用异常" ;; esac
else
  info "没有 nettest 客户端，跳过（跑 802 脚本会创建）"
fi

echo
echo "=== 8. 访问日志 ==="
N=$(kubectl -n "$NS" logs "$POD" -c istio-proxy --tail=200 2>/dev/null | grep -c 'inbound\|outbound' || true)
[ "$N" -gt 0 ] && ok "istio-proxy stdout 有 $N 条访问日志" || bad "访问日志为空（检查 cm istio 的 accessLogFile）"
kubectl -n "$NS" logs "$POD" -c istio-proxy --tail=200 2>/dev/null | grep -E 'inbound|outbound' | tail -2 | cut -c1-160 | sed 's/^/  /'

echo
echo "=== 9. 监控接入 ==="
M="kubectl -n monitoring exec deploy/prometheus -c prometheus -- sh -c"
$M 'wget -qO- "http://localhost:9090/api/v1/targets?state=active"' 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin)
its=[t for t in d['data']['activeTargets'] if t['labels'].get('job','').startswith('istio')]
up=[t for t in its if t['health']=='up']
print('  istio 相关 target: %d 个, up %d 个' % (len(its), len(up)))
for t in its:
    print('    %-12s %-44s %s' % (t['labels'].get('job'), t['scrapeUrl'][:44].replace('http://',''), t['health']))
" 2>/dev/null || bad "Prometheus 查询失败"
for q in 'count(istio_requests_total)' 'count(pilot_xds)' 'count(istio_agent_cert_expiry_seconds)'; do
  V=$($M "wget -qO- 'http://localhost:9090/api/v1/query?query=$q'" 2>/dev/null | python3 -c "import json,sys;r=json.load(sys.stdin)['data']['result'];print(r[0]['value'][1] if r else 0)" 2>/dev/null)
  echo "  $q = ${V:-0}"
done

echo
echo "=== 10. Grafana 看板 ==="
PW=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d)
kubectl -n monitoring exec deploy/grafana -- sh -c "wget -qO- 'http://admin:$PW@localhost:3000/api/search?query=Istio'" 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin)
print('  找到 %d 个 Istio 看板:' % len(d))
for x in d: print('   ', x['title'], '/', x['uid'])
" 2>/dev/null || info "Grafana 未就绪"

echo
echo "=== 11. 资源占用 ==="
kubectl -n istio-system top pod 2>/dev/null | sed 's/^/  /'
kubectl -n "$NS" top pod -l app="$APP" --containers 2>/dev/null | sed 's/^/  /'

echo
echo "=== 12. 配额与容量 ==="
kubectl -n "$NS" describe quota 2>/dev/null | sed -n '1,12p' | sed 's/^/  /'
echo "  节点: $(kubectl top node 2>/dev/null | tail -1)"

echo
if [ "$FAIL" -eq 0 ]; then
  echo "=== 验收通过（0 项失败） ==="
else
  echo "=== 验收有 $FAIL 项失败，见上面 [FAIL] ==="
fi
exit "$FAIL"