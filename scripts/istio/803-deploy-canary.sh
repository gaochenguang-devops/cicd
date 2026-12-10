#!/bin/bash
# 803-deploy-canary.sh —— 用 maven-demo 做一套灰度：两版本 + 权重 + 故障注入 + 重试
#
# 用法：
#   bash 803-deploy-canary.sh up       # 建 v2、灰度入口 Service、DR、VS，并跑 80/20 验证
#   bash 803-deploy-canary.sh weight 50 50
#   bash 803-deploy-canary.sh fault abort     # 对 v2 注入 100% 500
#   bash 803-deploy-canary.sh fault delay     # 注入 3s 延迟 + 1s 超时
#   bash 803-deploy-canary.sh retry           # 抖动后端（20% 500）验证重试价值
#   bash 803-deploy-canary.sh down            # 清理实验资源，恢复 v1 单版本
#
# 现场实测数据（1.0.64 = v1，1.0.65 = v2）：
#   权重 80/20 → 82/18；50/50 → 47/53；v2 100% → 20/20
#   故障注入 abort 100% → 10/10 失败，日志 response_flags=FI, fault_filter_abort
#   抖动后端 20% 失败：无重试 162/200（81%），attempts=4 后 200/200（100%）
set -uo pipefail
NS="${1:-dev-app}"; shift || true
ACTION="${1:-up}"; shift || true
HOST="maven-demo-canary.${NS}.svc.cluster.local"
V2IMG="192.168.200.12:30090/apps/maven-demo:1.0.65-1125220f4d83"

run() { kubectl -n "$NS" exec nettest -c nettest -- sh -c "$1" 2>/dev/null; }

need_client() {
  if ! kubectl -n "$NS" get pod nettest >/dev/null 2>&1; then
    echo "  [WARN] 没有 nettest 客户端，先跑 802-enforce-strict-mtls.sh"
  fi
}

distribution() {  # $1 = 次数
  local n="${1:-100}"
  run "for i in \$(seq 1 $n); do wget -qO- -T 5 http://maven-demo-canary:8080/; echo; done" \
    | grep -o '"version":"[^"]*"' | sort | uniq -c | sed 's/^/    /'
}

set_weight() {
  local w1="$1" w2="$2"
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata: {name: maven-demo-canary, namespace: $NS}
spec:
  hosts: [$HOST]
  http:
  - route:
    - destination: {host: $HOST, subset: v1, port: {number: 8080}}
      weight: $w1
    - destination: {host: $HOST, subset: v2, port: {number: 8080}}
      weight: $w2
EOF
  sleep 6
}

case "$ACTION" in
up)
  echo "=== 1. 给 v1 补 version / canary-group 标签（不动 selector） ==="
  kubectl -n "$NS" patch deploy maven-demo --type=merge \
    -p '{"spec":{"template":{"metadata":{"labels":{"version":"v1","canary-group":"maven-demo"}}}}}' | sed 's/^/  /'
  kubectl -n "$NS" rollout status deploy/maven-demo --timeout=240s 2>&1 | sed 's/^/  /'
  echo "  v1 labels: $(kubectl -n "$NS" get pod -l app=maven-demo -o jsonpath='{.items[0].metadata.labels}')"

  echo
  echo "=== 2. 部署 v2（独立 selector，避免被 v1 的 RS 认领） ==="
  kubectl -n "$NS" apply -f "$(dirname "$0")/../../manifests/istio/20-maven-demo-v2.yaml" | sed 's/^/  /'
  kubectl -n "$NS" rollout status deploy/maven-demo-v2 --timeout=240s 2>&1 | sed 's/^/  /'

  echo
  echo "=== 3. 灰度入口 Service ==="
  kubectl -n "$NS" apply -f "$(dirname "$0")/../../manifests/istio/21-maven-demo-canary-svc.yaml" | sed 's/^/  /'
  echo "  endpoints: $(kubectl -n "$NS" get endpoints maven-demo-canary -o jsonpath='{range .subsets[*]}{.addresses[*].ip}{" "}{end}')"

  echo
  echo "=== 4. DestinationRule + VirtualService ==="
  kubectl -n "$NS" apply -f "$(dirname "$0")/../../manifests/istio/22-destinationrule.yaml" | sed 's/^/  /'
  set_weight 80 20
  echo "  已下发 80/20"

  echo
  echo "=== 5. 打 100 次看分布 ==="
  need_client
  distribution 100
  echo "  （80/20 理论值 80/20，实测 82/18 属正常抖动）"
  ;;

weight)
  W1="${1:-50}"; W2="${2:-50}"
  echo "=== 切到 $W1 / $W2（不重启任何 Pod） ==="
  set_weight "$W1" "$W2"
  need_client
  distribution 100
  ;;

fault)
  MODE="${1:-abort}"
  if [ "$MODE" = "abort" ]; then
    echo "=== 对 v2 注入 100% HTTP 500 ==="
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata: {name: maven-demo-canary, namespace: $NS}
spec:
  hosts: [$HOST]
  http:
  - fault:
      abort: {percentage: {value: 100}, httpStatus: 500}
    route:
    - destination: {host: $HOST, subset: v2, port: {number: 8080}}
EOF
    sleep 6
    need_client
    echo -n "  10 次结果: "
    run 'for i in $(seq 1 10); do wget -qO- -T 5 http://maven-demo-canary:8080/ >/dev/null 2>&1 && echo OK || echo FAIL; done' \
      | sort | uniq -c | tr '\n' ' '; echo
    echo "  日志证据（response_flags 应为 FI）:"
    kubectl -n "$NS" logs nettest -c istio-proxy --tail=6 2>/dev/null | grep outbound | tail -2 | cut -c1-150 | sed 's/^/    /'
  else
    echo "=== 注入 3s 延迟 + 1s 超时 ==="
    cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata: {name: maven-demo-canary, namespace: $NS}
spec:
  hosts: [$HOST]
  http:
  - fault:
      delay: {percentage: {value: 100}, fixedDelay: 3s}
    timeout: 1s
    route:
    - destination: {host: $HOST, subset: v2, port: {number: 8080}}
EOF
    sleep 6
    need_client
    echo "  实测：fault.delay 在 router filter 之前生效，不被 route timeout 截断"
    echo "  （本例等待 3s 后返回 200；timeout 只约束上游真实响应时间，验证它需要真的慢后端）"
    run 'S=$(date +%s); wget -qO- -T 10 http://maven-demo-canary:8080/ >/tmp/o 2>/dev/null; E=$(date +%s); echo "    耗时=$((E-S))s 返回=$(head -c 60 /tmp/o)"'
  fi
  ;;

retry)
  echo "=== 部署一个 20% 概率 500 的抖动后端（v3） ==="
  cat <<'EOF' | kubectl apply -f - >/dev/null
apiVersion: v1
kind: ConfigMap
metadata: {name: nginx-500-conf, namespace: dev-app}
data:
  default.conf: |
    split_clients "$request_id" $fault { 20% bad; * good; }
    server {
      listen 8080;
      location /healthz { return 200 "ok\n"; }
      location / {
        if ($fault = bad) { return 500 "flaky\n"; }
        return 200 '{"app":"maven-demo","version":"flaky-20pct","ok":true}';
      }
    }
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: maven-demo-v3broken, namespace: dev-app, labels: {app: maven-demo-v3broken, version: v3, canary-group: maven-demo}}
spec:
  replicas: 1
  selector: {matchLabels: {app: maven-demo-v3broken}}
  template:
    metadata:
      labels: {app: maven-demo-v3broken, version: v3, canary-group: maven-demo}
      annotations: {sidecar.istio.io/proxyCPULimit: "300m", sidecar.istio.io/proxyMemoryLimit: "256Mi"}
    spec:
      containers:
      - name: nginx
        image: nginx:1.27-alpine
        ports: [{containerPort: 8080, name: http}]
        volumeMounts: [{name: conf, mountPath: /etc/nginx/conf.d}]
        resources: {requests: {cpu: 20m, memory: 16Mi}, limits: {cpu: 100m, memory: 64Mi}}
      volumes:
      - {name: conf, configMap: {name: nginx-500-conf}}
EOF
  kubectl -n "$NS" rollout status deploy/maven-demo-v3broken --timeout=180s 2>&1 | sed 's/^/  /'
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: networking.istio.io/v1
kind: DestinationRule
metadata: {name: maven-demo-canary, namespace: $NS}
spec:
  host: $HOST
  subsets:
  - {name: v1, labels: {version: v1}}
  - {name: v2, labels: {version: v2}}
  - {name: v3, labels: {version: v3}}
EOF

  echo
  echo "=== 对照组：100% v3，无重试 ==="
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata: {name: maven-demo-canary, namespace: $NS}
spec:
  hosts: [$HOST]
  http:
  - route:
    - destination: {host: $HOST, subset: v3, port: {number: 8080}}
EOF
  sleep 6
  need_client
  run 'ok=0;bad=0; for i in $(seq 1 200); do if wget -qO- -T 5 http://maven-demo-canary:8080/ >/dev/null 2>&1; then ok=$((ok+1)); else bad=$((bad+1)); fi; done; echo "    无重试: 成功=$ok 失败=$bad"'

  echo
  echo "=== 实验组：同样 v3，开 attempts=4 retryOn 5xx ==="
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata: {name: maven-demo-canary, namespace: $NS}
spec:
  hosts: [$HOST]
  http:
  - retries: {attempts: 4, perTryTimeout: 2s, retryOn: 5xx}
    route:
    - destination: {host: $HOST, subset: v3, port: {number: 8080}}
EOF
  sleep 6
  run 'ok=0;bad=0; for i in $(seq 1 200); do if wget -qO- -T 5 http://maven-demo-canary:8080/ >/dev/null 2>&1; then ok=$((ok+1)); else bad=$((bad+1)); fi; done; echo "    开重试: 成功=$ok 失败=$bad"'
  echo "  （实测 162/200 → 200/200；注意重试会回到同一个 subset，所以对"整桶坏"的后端无效）"
  ;;

down)
  echo "=== 清理实验资源，恢复 v1 单版本 ==="
  kubectl -n "$NS" delete deploy maven-demo-v3broken --ignore-not-found 2>&1 | sed 's/^/  /'
  kubectl -n "$NS" delete cm nginx-500-conf --ignore-not-found 2>&1 | sed 's/^/  /'
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: networking.istio.io/v1
kind: DestinationRule
metadata: {name: maven-demo-canary, namespace: $NS}
spec:
  host: $HOST
  trafficPolicy:
    connectionPool:
      tcp: {maxConnections: 100}
      http: {http2MaxRequests: 1000}
  subsets:
  - {name: v1, labels: {version: v1}}
  - {name: v2, labels: {version: v2}}
---
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata: {name: maven-demo-canary, namespace: $NS}
spec:
  hosts: [$HOST]
  http:
  - route:
    - destination: {host: $HOST, subset: v1, port: {number: 8080}}
      weight: 100
EOF
  sleep 5
  need_client
  echo -n "  恢复校验: "; run 'wget -qO- -T 5 http://maven-demo-canary:8080/' | head -c 100; echo
  echo -n "  原业务 Service: "; run 'wget -qO- -T 5 http://maven-demo:8080/' | head -c 100; echo
  ;;

*)
  echo "未知动作: $ACTION"; echo "可用: up | weight W1 W2 | fault abort|delay | retry | down"; exit 1 ;;
esac