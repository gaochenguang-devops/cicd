#!/bin/bash
# 634-wire-otel-traces.sh —— 给现有 OTel Collector 补上 traces 管道，指向 Jaeger
#
# 背景：monitoring/otel-collector 原来只跑 metrics + logs 两条管道，
#       配置末尾留了注释"traces 暂不建管道……接入时新增 otlp → otlp/tempo"。
#       本脚本就是按那句注释把管道建起来，出口换成 Jaeger。
#
# 为什么让应用打 Collector 而不是直连 Jaeger：
#   1) 应用只认 otel-collector.monitoring:4317 一个地址，后端换 Tempo/Jaeger 不用动应用
#   2) Collector 侧统一做 batch、k8sattributes（补 pod/ns 标签）、限流
#   3) 直连 Jaeger 也不是不行，两条路都通，见文档第 7 章
#
# 用法：
#   bash 634-wire-otel-traces.sh            # 接入（默认）
#   bash 634-wire-otel-traces.sh check      # 只检查现状
#   bash 634-wire-otel-traces.sh verify     # 验证三条管道都活着
#   bash 634-wire-otel-traces.sh rollback   # 还原到接入前的配置
set -uo pipefail
cd "$(dirname "$0")" 2>/dev/null || true

NS=monitoring
CM=otel-collector-config
BK_DIR=/root/otel-jaeger-backup
JAEGER_EP=jaeger.tracing.svc.cluster.local:4317

hr() { printf '%.0s-' {1..72}; echo; }

fetch_cfg() { kubectl -n "$NS" get cm "$CM" -o jsonpath='{.data.config\.yaml}'; }

do_check() {
  echo "=== 现状 ==="
  hr
  echo "[1] Collector 版本与 Pod"
  kubectl -n $NS get ds otel-collector -o jsonpath='  镜像: {.spec.template.spec.containers[0].image}{"\n"}'
  kubectl -n $NS get pod -l app=otel-collector 2>/dev/null | sed 's/^/  /'

  echo
  echo "[2] 现有管道"
  fetch_cfg | sed -n '/^  pipelines:/,$p' | sed 's/^/  /'

  echo
  echo "[3] 是否已接 Jaeger"
  if fetch_cfg | grep -q 'otlp/jaeger'; then
    echo "  已接入"
  else
    echo "  未接入（这就是要补的）"
  fi

  echo
  echo "[4] Jaeger 侧是否可达（从 Collector Pod 里探）"
  kubectl -n $NS exec ds/otel-collector -- sh -c \
    "wget -qO- --timeout=3 http://jaeger.tracing.svc.cluster.local:16686/api/v3/services 2>/dev/null | head -c 120" 2>/dev/null \
    | sed 's/^/  /'
  echo
}

do_apply() {
  mkdir -p "$BK_DIR"
  local ts; ts=$(date +%Y%m%d-%H%M%S)
  echo "=== 1. 备份 ==="
  kubectl -n $NS get cm $CM -o yaml > "$BK_DIR/otel-collector-config-$ts.yaml"
  echo "  $BK_DIR/otel-collector-config-$ts.yaml"
  fetch_cfg > "$BK_DIR/config-$ts.yaml"
  echo "  $BK_DIR/config-$ts.yaml"

  echo
  echo "=== 2. 改配置 ==="
  fetch_cfg > /tmp/otel-config.yaml
  if grep -q 'otlp/jaeger' /tmp/otel-config.yaml; then
    echo "  已存在 otlp/jaeger，跳过修改"
  else
    python3 - "$JAEGER_EP" <<'PY'
import sys
ep = sys.argv[1]
p = "/tmp/otel-config.yaml"
cfg = open(p, encoding="utf-8").read()

EXPORTER = f"""
  # ── 追踪出口：把 traces 推给 tracing/jaeger（Jaeger v2 的 OTLP gRPC 4317）──
  # tls.insecure 必须写：Jaeger 的 OTLP 接收口没开 TLS，不写会 x509 校验失败。
  # sending_queue 必须开：Jaeger 重启的几十秒里，span 先排进队列而不是直接丢。
  otlp/jaeger:
    endpoint: {ep}
    tls:
      insecure: true
    timeout: 10s
    retry_on_failure:
      enabled: true
      initial_interval: 5s
      max_interval: 30s
    sending_queue:
      enabled: true
      queue_size: 5000
"""

if "otlp/jaeger:" not in cfg:
    if "\nservice:\n" not in cfg:
        sys.exit("锚点 '\\nservice:\\n' 未找到，配置结构不符，放弃")
    cfg = cfg.replace("\nservice:\n", EXPORTER + "\nservice:\n", 1)

OLD_TAIL = """    # traces 暂不建管道：当前没有应用埋点，也没有 Tempo/Jaeger 后端。
    # 接入时新增：
    #   receivers: [otlp] → processors: [memory_limiter, k8sattributes, batch] → exporters: [otlp/tempo]
"""
NEW_TAIL = """    # traces：应用把 span 发到本 Collector 的 4317/4318，这里再统一转发给 Jaeger。
    # otlp receiver 被三条管道复用是安全的——OTel 按信号类型分流，
    # metrics/logs 的数据不会误进 traces 管道。
    # k8sattributes 放在 traces 里，是为了让每个 span 都带上 k8s.pod.name / namespace，
    # 这样在 Jaeger UI 里能直接看出这条链路是哪个 Pod 发的。
    traces:
      receivers: [otlp]
      processors: [memory_limiter, k8sattributes, batch]
      exporters: [otlp/jaeger]
"""

if OLD_TAIL in cfg:
    cfg = cfg.replace(OLD_TAIL, NEW_TAIL, 1)
elif "    traces:\n" not in cfg:
    # 注释被改过时，退化成直接追加到 pipelines 末尾
    cfg = cfg.rstrip("\n") + "\n" + NEW_TAIL
else:
    print("  traces 管道已存在，跳过")

open(p, "w", encoding="utf-8").write(cfg)
print("  配置已生成")
PY
    [ $? -ne 0 ] && { echo "  [FAIL] 生成配置失败"; exit 1; }

    echo
    echo "=== 3. 写回 ConfigMap ==="
    kubectl -n $NS create cm $CM --from-file=config.yaml=/tmp/otel-config.yaml \
      --dry-run=client -o yaml | kubectl apply -f -
  fi

  echo
  echo "=== 4. 配置校验（不校验就重启，配置写错会让 metrics/logs 一起断）==="
  # 校验 Pod 必须把 DaemonSet 的几个挂载点一起挂上，否则 validate 会因为
  # "invalid root_path: stat /hostfs: no such file or directory" 误报——
  # 那是自检环境缺件，不是配置写错。
  kubectl -n $NS delete pod otel-config-validate --ignore-not-found >/dev/null 2>&1
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: otel-config-validate
  namespace: $NS
spec:
  restartPolicy: Never
  containers:
    - name: v
      image: docker.io/otel/opentelemetry-collector-contrib:0.160.0
      imagePullPolicy: IfNotPresent
      args: ["validate","--config=/etc/otel/config.yaml"]
      # resource/add_node 里用了 env 占位符（K8S_NODE_NAME），校验 Pod 也得有，
      # 否则变量展开成空串，validate 会报
      # "error with key host.name: Either field value ... must be specified"
      # 注意：这里不能直接把那两个美元大括号写进注释——heredoc 是未引号形式，
      # shell 会尝试展开，在 set -u 下直接 "env: unbound variable" 退出。
      env:
        - name: K8S_NODE_NAME
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName
      volumeMounts:
        - name: cfg
          mountPath: /etc/otel
        - name: hostfs
          mountPath: /hostfs
          readOnly: true
        - name: varlogpods
          mountPath: /var/log/pods
          readOnly: true
  volumes:
    - name: cfg
      configMap:
        name: $CM
    - name: hostfs
      hostPath:
        path: /
    - name: varlogpods
      hostPath:
        path: /var/log/pods
EOF
  sleep 10
  local vout
  vout=$(kubectl -n $NS logs otel-config-validate 2>&1)
  echo "$vout" | sed 's/^/    /'
  if echo "$vout" | grep -qiE "error|invalid|unrecognized|unknown"; then
    echo "  [FAIL] 配置校验不通过，CM 已改动但 Pod 未重启，先回滚："
    echo "         bash $0 rollback"
    kubectl -n $NS logs otel-config-validate 2>&1 | tail -20
    exit 1
  fi
  echo "  校验通过"
  kubectl -n $NS delete pod otel-config-validate --ignore-not-found >/dev/null 2>&1

  echo
  echo "=== 5. 重启 DaemonSet（配置是只读挂载，必须重建 Pod 才生效）==="
  echo "  注意：重建期间 metrics/logs 采集会有 20~60s 缺口，属于预期"
  kubectl -n $NS rollout restart ds/otel-collector
  kubectl -n $NS rollout status ds/otel-collector --timeout=240s

  echo
  echo "=== 6. 验证 ==="
  do_verify
}

do_verify() {
  echo "=== 1. Collector Pod 正常 ==="
  kubectl -n $NS get pod -l app=otel-collector -o wide | sed 's/^/  /'

  echo
  echo "=== 2. 三条管道都在（启动日志里应能看到三条 pipeline 就绪）==="
  # 过滤掉 prometheusexporter 的 "connection reset by peer"：
  # 那是 Prometheus/curl 抓完就断开产生的正常噪音，跟配置无关，
  # 不滤掉会淹没真正有意义的行。
  kubectl -n $NS logs -l app=otel-collector --tail=300 2>/dev/null \
    | grep -viE "prometheusexporter|connection reset" \
    | grep -iE "Everything is ready|otlp/jaeger|jaeger" | tail -5 | cut -c1-220 | sed 's/^/  /'
  echo "  （只显示关键行；无 error 即正常）"

  echo
  echo "=== 3. 原有的 metrics 抓取没被打断（8889 还在出数）==="
  # 注意：Collector 镜像是 distroless，没有 sh/bash，kubectl exec 进不去，
  # 所以这里从宿主机直接打——DaemonSet 开了 hostNetwork，8889 就监听在节点上。
  local m
  m=$(curl -s --max-time 8 http://127.0.0.1:8889/metrics 2>/dev/null | grep -cE '^(system_|kube_|container_)')
  echo "  system_/kube_/container_ 指标条数: ${m:-0}"
  [ "${m:-0}" -gt 0 ] && echo "  metrics 管道正常" || echo "  [WARN] 8889 没数，检查 Prometheus 抓取目标"

  echo
  echo "=== 4. 端到端：往 Collector 发一个 span，看 Jaeger 收没收到 ==="
  local tid="cc11dd22ee33ff44001122334455$(date +%M%S)"
  cat > /tmp/wire-test.json <<JSON
{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"otel-wire-test"}}]},"scopeSpans":[{"scope":{"name":"wire"},"spans":[{"traceId":"${tid}","spanId":"11223344556677aa","name":"via-collector","kind":1,"startTimeUnixNano":"1765000000000000000","endTimeUnixNano":"1765000003000000000"}]}]}]}
JSON
  curl -s -o /dev/null -w "  POST 127.0.0.1:4318/v1/traces -> %{http_code}\n" --max-time 10 \
    -X POST -H "Content-Type: application/json" --data @/tmp/wire-test.json http://127.0.0.1:4318/v1/traces
  sleep 6

  local svc
  svc=$(kubectl -n tracing exec deploy/jaeger -c jaeger -- \
        wget -qO- --timeout=5 http://127.0.0.1:16686/api/v3/services 2>/dev/null)
  echo "  Jaeger services: ${svc:0:240}"
  if echo "$svc" | grep -q 'otel-wire-test'; then
    echo "  >>> 打通：应用 → Collector → Jaeger 全链路正常"
  else
    echo "  >>> [WARN] 没收到，查：kubectl -n monitoring logs -l app=otel-collector --tail=50"
  fi

  echo
  echo "=== 5. logs 管道也没被打断（Loki 里有 label）==="
  # Loki 没在宿主机暴露 3100，只能进 Pod 查；它基于 alpine，有 wget
  local loki
  loki=$(kubectl -n $NS exec deploy/loki -- \
         wget -qO- --timeout=5 http://127.0.0.1:3100/loki/api/v1/labels 2>/dev/null | head -c 200)
  echo "  Loki labels: ${loki:-（查不到，手动验证：Grafana → Explore → Loki）}"

  echo
  hr
}

do_rollback() {
  local bk
  bk=$(ls -t "$BK_DIR"/otel-collector-config-*.yaml 2>/dev/null | head -1)
  [ -f "$bk" ] || { echo "没有备份可还原（$BK_DIR）"; exit 1; }
  echo "从 $bk 还原"
  kubectl apply -f "$bk"
  kubectl -n $NS rollout restart ds/otel-collector
  kubectl -n $NS rollout status ds/otel-collector --timeout=240s
  echo "已回滚，traces 管道已移除"
}

case "${1:-apply}" in
  check)    do_check ;;
  apply)    do_apply ;;
  verify)   do_verify ;;
  rollback) do_rollback ;;
  *) echo "用法: bash $0 {check|apply|verify|rollback}"; exit 1 ;;
esac