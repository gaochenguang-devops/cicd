#!/bin/bash
# 801-enable-injection.sh —— 给命名空间开启 sidecar 自动注入并验证
#
# 用法：bash 801-enable-injection.sh [命名空间]   # 默认 dev-app
#
# 两个必须知道的点：
# 1. 打 istio-injection=enabled 只影响"之后创建"的 Pod，已运行的 Pod 不会自动补 sidecar。
# 2. 重建必须用「删 Pod」而不是 kubectl rollout restart：
#    dev/test 的 maven-demo Deployment 被 ArgoCD 自愈盯着，
#    rollout restart 会往 Pod template 写 restartedAt annotation，
#    触发 ArgoCD 的 diff 比对。删 Pod 由 ReplicaSet 自愈重建，spec 不变。
set -uo pipefail
NS="${1:-dev-app}"
APP="${APP:-maven-demo}"

echo "=== 0. 当前状态 ==="
kubectl get ns "$NS" --show-labels | sed 's/^/  /'
echo "  已有 sidecar 的 Pod:"
kubectl -n "$NS" get pod -o json 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin); n=0
for p in d['items']:
    if 'istio-proxy' in [c['name'] for c in p['spec']['containers']]:
        print('   ', p['metadata']['name']); n+=1
print('    （共 %d 个）' % n)
"

echo
echo "=== 1. 打注入标签 ==="
kubectl label namespace "$NS" istio-injection=enabled --overwrite | sed 's/^/  /'
kubectl get ns "$NS" --show-labels | sed 's/^/  /'

echo
echo "=== 2. 重建 Pod（删 Pod，不动 Deployment spec） ==="
OLD=$(kubectl -n "$NS" get pod -l app="$APP" -o jsonpath='{.items[*].metadata.name}')
echo "  删除: $OLD"
kubectl -n "$NS" delete pod -l app="$APP" 2>&1 | sed 's/^/  /'
kubectl -n "$NS" rollout status deploy/"$APP" --timeout=240s 2>&1 | sed 's/^/  /'

echo
echo "=== 3. 验证注入结果 ==="
kubectl -n "$NS" get pod -l app="$APP" -o wide | sed 's/^/  /'
kubectl -n "$NS" get pod -l app="$APP" -o json | python3 -c "
import json,sys
d=json.load(sys.stdin)
ok=True
for p in d['items']:
    cs={c['name']:c for c in p['status'].get('containerStatuses') or []}
    names=list(cs)
    ipstatus=[p['metadata'].get('annotations',{}).get('sidecar.istio.io/status') is not None]
    print('  %-40s 容器=%s' % (p['metadata']['name'], names))
    for n,c in cs.items():
        print('     %-14s ready=%s restarts=%s' % (n, c['ready'], c['restartCount']))
        if not c['ready']: ok=False
    if 'istio-proxy' not in names:
        print('     [FAIL] 没有 istio-proxy，注入未生效')
        ok=False
print()
print('  注入结论:', 'OK' if ok else 'FAIL')
sys.exit(0 if ok else 1)
"
RC=$?

echo
echo "=== 4. sidecar 是否拿到证书 ==="
POD=$(kubectl -n "$NS" get pod -l app="$APP" -o jsonpath='{.items[0].metadata.name}')
istioctl proxy-config secret "$POD" -n "$NS" 2>&1 | head -4 | sed 's/^/  /'
echo "  说明：default 行 STATUS=ACTIVE、NOT AFTER 在 24h 内，说明 istiod 已签发工作负载证书"

echo
echo "=== 5. 代理是否同步到配置 ==="
istioctl proxy-status 2>&1 | grep -E "NAME|$NS" | sed 's/^/  /'
echo "  说明：SUBSCRIBED TYPES 应为 CDS,LDS,EDS,RDS 四类（只到 gateway 的通常是 3 类）"

echo
echo "=== 6. 应用功能是否无损 ==="
IP=$(kubectl -n "$NS" get pod -l app="$APP" -o jsonpath='{.items[0].status.podIP}')
echo -n "  节点直连 $IP:8080 → "
curl -s --max-time 8 -o /tmp/app.out -w 'HTTP %{http_code} %{time_total}s' "http://$IP:8080/" && echo && head -c 120 /tmp/app.out && echo
echo "  说明：PERMISSIVE 模式下明文可通；下发 STRICT 后这条会变成连接失败，属预期"

echo
echo "=== 7. 访问日志是否落到 stdout ==="
kubectl -n "$NS" logs "$POD" -c istio-proxy --tail=5 2>/dev/null | grep -E 'inbound|outbound' | tail -2 | sed 's/^/  /'
echo "  说明：出现 \"GET / HTTP/1.1\" 200 ... inbound|8080|| 即表示访问日志已生效"

exit $RC