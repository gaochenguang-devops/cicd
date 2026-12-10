#!/bin/bash
# 802-enforce-strict-mtls.sh —— 下发 STRICT mTLS 并做三方对照验证
#
# 用法：bash 802-enforce-strict-mtls.sh [命名空间]   # 默认 dev-app
#
# 为什么必须显式下发：不配置 PeerAuthentication 时默认是 PERMISSIVE，
# 明文请求照样能进（只是"能加密就加密"）。要真正拒绝网格外明文，必须 STRICT。
#
# 三个对照点（缺一不可）：
#   A. mesh 内（有 sidecar）→ 应通
#   B. 节点直连 Pod IP（明文）→ 应被拒
#   C. 其他命名空间未注入的 Pod → 应被拒
set -uo pipefail
NS="${1:-dev-app}"
APP="${APP:-maven-demo}"
HOST="${APP}.${NS}.svc.cluster.local"

echo "=== 0. 下发前的 mTLS 模式 ==="
POD=$(kubectl -n "$NS" get pod -l app="$APP" -o jsonpath='{.items[0].metadata.name}')
istioctl x describe pod "$POD" -n "$NS" 2>&1 | grep -A2 'Effective PeerAuthentication' | sed 's/^/  /'

echo
echo "=== 1. 下发 STRICT ==="
cat <<EOF | kubectl apply -f -
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: default
  namespace: $NS
spec:
  mtls:
    mode: STRICT
EOF
sleep 8
istioctl x describe pod "$POD" -n "$NS" 2>&1 | grep -A4 'Effective PeerAuthentication' | sed 's/^/  /'

echo
echo "=== 2. 准备 mesh 内客户端 ==="
# proxyv2 是 distroless，exec 进 sidecar 里没有 curl/wget，必须另起 Pod
kubectl -n "$NS" delete pod nettest --ignore-not-found >/dev/null 2>&1
cat <<EOF | kubectl apply -f - >/dev/null 2>&1
apiVersion: v1
kind: Pod
metadata:
  name: nettest
  namespace: $NS
  labels: {app: nettest}
  annotations:
    sidecar.istio.io/proxyCPULimit: "300m"
    sidecar.istio.io/proxyMemoryLimit: "256Mi"
spec:
  containers:
  - name: nettest
    image: busybox:1.36
    command: ["sleep", "1800"]
    resources:
      requests: {cpu: 20m, memory: 16Mi}
      limits: {cpu: 100m, memory: 64Mi}
EOF
echo -n "  等待 nettest 双容器就绪"
for i in $(seq 1 30); do
  A=$(kubectl -n "$NS" get pod nettest -o jsonpath='{.status.containerStatuses[?(@.name=="nettest")].ready}' 2>/dev/null)
  S=$(kubectl -n "$NS" get pod nettest -o jsonpath='{.status.containerStatuses[?(@.name=="istio-proxy")].ready}' 2>/dev/null)
  [ "$A" = "true" ] && [ "$S" = "true" ] && break
  echo -n "."; sleep 5
done
echo
echo "  容器: $(kubectl -n "$NS" get pod nettest -o jsonpath='{.spec.containers[*].name}') ready=$(kubectl -n "$NS" get pod nettest -o jsonpath='{.status.containerStatuses[*].ready}')"

echo
echo "=== 3. 三方对照 ==="
echo -n "  A. mesh 内 nettest → Service（走 mTLS）: "
kubectl -n "$NS" exec nettest -c nettest -- wget -qO- -T 8 "http://$HOST:8080/" 2>&1 | head -c 130; echo

IP=$(kubectl -n "$NS" get pod -l app="$APP" -o jsonpath='{.items[0].status.podIP}')
echo -n "  B. 节点直连 $IP:8080（明文）: "
CODE=$(curl -s --max-time 8 -o /dev/null -w '%{http_code}' "http://$IP:8080/" 2>/dev/null)
if [ "$CODE" = "000" ]; then echo "连接被拒（HTTP 000）— 符合 STRICT 预期"; else echo "HTTP $CODE — [FAIL] 明文仍然可通"; fi

echo -n "  C. test-app 未注入的 Pod → dev-app（明文跨命名空间）: "
OUT=$(kubectl -n test-app exec deploy/maven-demo -- wget -qO- -T 8 "http://$APP.$NS.svc.cluster.local:8080/" 2>&1 | head -c 90)
echo "$OUT"
case "$OUT" in
  *"reset by peer"*|*"refused"*|*error*) echo "      → 被拒绝，符合 STRICT 预期" ;;
  *'"app"'*) echo "      → [FAIL] 明文跨命名空间仍然可通" ;;
  *) echo "      → 结果需人工判断" ;;
esac

echo
echo "=== 4. 访问日志里的 mTLS 证据 ==="
kubectl -n "$NS" logs "$POD" -c istio-proxy --tail=15 2>/dev/null | grep -E 'inbound|outbound' | tail -3 | sed 's/^/  /'

echo
echo "=== 5. 兼容性提醒 ==="
echo "  STRICT 之后，以下来源会全部失败（属预期，需要放行就改 PERMISSIVE 或加 portLevelMtls）："
echo "    - 节点上直接 curl Pod IP / Prometheus 走 pod IP 抓 /metrics"
echo "    - 未注入 sidecar 的命名空间（test-app / prod-app）跨命名空间调用"
echo "    - Kubelet 的 httpGet 探针不受影响（由 kubelet 发起但走 Pod 网络，PERMISSIVE 下也可通；"
echo "      若出现探针失败，改用 exec 探针或下发 portLevelMtls 放行具体端口）"
echo
echo "=== 完成 ==="