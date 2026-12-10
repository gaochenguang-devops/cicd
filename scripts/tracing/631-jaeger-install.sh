#!/bin/bash
# 631-jaeger-install.sh —— 在单节点 K8s 上部署 Jaeger v2.23.0（单副本 all-in-one + Badger）
#
# 幂等：重复执行只做 apply 覆盖，不会删数据卷。
# 前置：
#   1) Harbor 里已有 192.168.200.12:30090/library/jaeger:2.23.0（跑 630-jaeger-image.sh）
#   2) manifests/tracing/*.yaml 已上传到 $MANIFEST_DIR
#
# 用法：
#   bash 631-jaeger-install.sh              # 安装（默认动作）
#   bash 631-jaeger-install.sh check        # 只做前置检查，不动集群
#   bash 631-jaeger-install.sh install      # 安装 / 覆盖更新
#   bash 631-jaeger-install.sh verify       # 部署后验收（会真发一条 trace 进去）
#   bash 631-jaeger-install.sh status       # 看现状
#   bash 631-jaeger-install.sh uninstall    # 删除（默认保留 PVC）
#   KEEP_DATA=0 bash 631-jaeger-install.sh uninstall   # 连数据一起删
set -uo pipefail
cd "$(dirname "$0")" 2>/dev/null || true

DIR="${MANIFEST_DIR:-/root/gw-manifests/tracing}"
NS=tracing
IMAGE=192.168.200.12:30090/library/jaeger:2.23.0

hr() { printf '%.0s-' {1..72}; echo; }

# ---------------------------------------------------------------- check
do_check() {
  local rc=0
  echo "=== 前置检查 ==="
  hr

  echo "[1] 集群连通"
  if kubectl get node >/dev/null 2>&1; then
    echo "    OK  $(kubectl get node --no-headers | wc -l) 个节点"
  else
    echo "    FAIL kubectl 不可用"; return 1
  fi

  echo "[2] 清单文件 ($DIR)"
  for f in 00-namespace.yaml 10-jaeger-config.yaml 20-jaeger.yaml; do
    if [ -f "$DIR/$f" ]; then
      echo "    OK  $f  ($(wc -l <"$DIR/$f") 行)"
    else
      echo "    FAIL 缺少 $DIR/$f"; rc=1
    fi
  done
  [ $rc -ne 0 ] && echo "         请先上传 cicd/manifests/tracing/ 到 $DIR"

  echo "[3] 镜像是否已进 Harbor"
  # 不用 Harbor API 判断（本环境 shell 里 curl 打 API 会返回 000），
  # 直接看本地 podman 有没有这个 tag，以及被 containerd 拉过没有
  if podman images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | grep -q "^${IMAGE}$"; then
    echo "    OK  podman 本地已有 $IMAGE"
  else
    echo "    WARN podman 本地没有，请先跑 630-jaeger-image.sh"
  fi
  if crictl images 2>/dev/null | grep -q "library/jaeger"; then
    echo "    OK  containerd 已缓存（kubelet 拉过）"
  else
    echo "    INFO containerd 还没拉过，部署时首次会拉（约 123MB）"
  fi

  echo "[4] StorageClass"
  if kubectl get sc longhorn >/dev/null 2>&1; then
    echo "    OK  longhorn 存在"
  else
    echo "    FAIL 没有 longhorn StorageClass"; rc=1
  fi

  echo "[5] CPU 余量（Jaeger 要 200m requests）"
  local avail
  avail=$(kubectl describe node 2>/dev/null | awk '/Allocated resources/,/Ephemeral/' | grep '^  cpu' | head -1)
  echo "    当前: ${avail:-取不到}"
  echo "    注意：单节点已占 90% 左右，若这里只剩不到 200m，Jaeger 会 Pending"

  echo "[6] 30090 端口（Harbor registry）"
  if curl -s -o /dev/null --max-time 5 http://192.168.200.12:30090/v2/ ; then
    echo "    OK  registry 可连（401 属正常，说明服务在）"
  else
    echo "    WARN 连不上 30090"
  fi

  echo
  hr
  [ $rc -eq 0 ] && echo "检查通过，可以执行：bash $0 install" || echo "检查未通过，请先处理上面的 FAIL"
  return $rc
}

# -------------------------------------------------------------- install
do_install() {
  echo "=== 0. 前置 ==="
  for f in 00-namespace.yaml 10-jaeger-config.yaml 20-jaeger.yaml; do
    [ -f "$DIR/$f" ] || { echo "  [FAIL] 缺少 $DIR/$f"; exit 1; }
  done
  echo "  清单目录: $DIR"

  echo
  echo "=== 1. 命名空间 ==="
  kubectl apply -f "$DIR/00-namespace.yaml"
  kubectl get ns $NS --no-headers

  echo
  echo "=== 2. 配置 + 存储 + 工作负载 ==="
  # 注意：PVC 已经存在时 apply 不会改大小（k8s 不允许缩容），只会保持原样
  kubectl apply -f "$DIR/10-jaeger-config.yaml"
  kubectl apply -f "$DIR/20-jaeger.yaml"

  echo
  echo "=== 3. 等 PVC 绑定 ==="
  for i in $(seq 1 30); do
    phase=$(kubectl -n $NS get pvc jaeger-badger -o jsonpath='{.status.phase}' 2>/dev/null)
    [ "$phase" = "Bound" ] && break
    printf '  [%02d] pvc=%s 等待中...\n' "$i" "${phase:-未创建}"
    sleep 4
  done
  kubectl -n $NS get pvc jaeger-badger

  echo
  echo "=== 4. 等 Pod 就绪（首次要拉 123MB 镜像，给 5 分钟）==="
  kubectl -n $NS rollout status deploy/jaeger --timeout=300s || {
    echo "  [FAIL] 没就绪，下面是现场："
    kubectl -n $NS get pod -o wide
    echo "  --- 最近事件 ---"
    kubectl -n $NS describe pod -l app=jaeger | tail -25
    echo "  --- 日志 ---"
    kubectl -n $NS logs -l app=jaeger --tail=30 2>/dev/null
    exit 1
  }

  echo
  echo "=== 5. 结果 ==="
  kubectl -n $NS get pod,svc,pvc -o wide

  echo
  echo "=== 6. 镜像版本确认 ==="
  kubectl -n $NS get pod -l app=jaeger -o jsonpath='{.items[0].spec.containers[0].image}{"\n"}'

  echo
  hr
  echo "访问入口："
  echo "  UI          http://192.168.200.12:30686"
  echo "  OTLP gRPC   jaeger.tracing.svc.cluster.local:4317"
  echo "  OTLP HTTP   http://jaeger.tracing.svc.cluster.local:4318"
  echo
  echo "下一步：bash $0 verify"
}

# --------------------------------------------------------------- verify
do_verify() {
  local pass=0 fail=0
  ok()   { echo "  [PASS] $1"; pass=$((pass+1)); }
  bad()  { echo "  [FAIL] $1"; fail=$((fail+1)); }

  echo "=== 1. Pod 与 PVC ==="
  kubectl -n $NS get pod -l app=jaeger -o wide
  ready=$(kubectl -n $NS get pod -l app=jaeger -o jsonpath='{.items[0].status.containerStatuses[0].ready}' 2>/dev/null)
  [ "$ready" = "true" ] && ok "Pod 就绪" || bad "Pod 未就绪"
  phase=$(kubectl -n $NS get pvc jaeger-badger -o jsonpath='{.status.phase}' 2>/dev/null)
  [ "$phase" = "Bound" ] && ok "PVC Bound（$(kubectl -n $NS get pvc jaeger-badger -o jsonpath='{.spec.resources.requests.storage}')）" || bad "PVC=$phase"

  echo
  echo "=== 2. 健康检查 13133/status ==="
  body=$(kubectl -n $NS exec deploy/jaeger -c jaeger -- \
         wget -qO- --timeout=3 http://127.0.0.1:13133/status 2>/dev/null)
  echo "  $body" | head -c 200; echo
  echo "$body" | grep -q '"healthy":true' && ok "healthy=true" || bad "健康检查不通过"

  echo
  echo "=== 3. Badger 真的落在 PVC 上（不是 /tmp）==="
  dir=$(kubectl -n $NS logs -l app=jaeger --tail=200 2>/dev/null | grep -oE '"Dir":"[^"]*"' | head -1)
  echo "  实际目录: ${dir:-取不到}"
  echo "$dir" | grep -q '/badger/keys' && ok "Badger 使用 /badger/keys（持久化）" || bad "Badger 没落在 PVC 上"
  kubectl -n $NS exec deploy/jaeger -c jaeger -- ls -l /badger/keys 2>/dev/null | head -5 | sed 's/^/    /'

  echo
  echo "=== 4. 注入一条 trace（走 OTLP/HTTP 4318）==="
  # traceId 必须是 32 位十六进制：28 位固定前缀 + 4 位秒数
  local tid="5b8efff798038103d269b633813f$(date +%M%S)"
  kubectl -n $NS exec deploy/jaeger -c jaeger -- sh -c "cat > /tmp/t.json <<'JSON'
{\"resourceSpans\":[{\"resource\":{\"attributes\":[{\"key\":\"service.name\",\"value\":{\"stringValue\":\"jaeger-verify\"}}]},\"scopeSpans\":[{\"scope\":{\"name\":\"verify\"},\"spans\":[{\"traceId\":\"${tid}\",\"spanId\":\"aabbccddeeff0011\",\"name\":\"verify-span\",\"kind\":1,\"startTimeUnixNano\":\"1765000000000000000\",\"endTimeUnixNano\":\"1765000002000000000\"}]}]}]}
JSON
wget -qO- --timeout=5 --header='Content-Type: application/json' --post-file=/tmp/t.json http://127.0.0.1:4318/v1/traces >/dev/null 2>&1 && echo SENT || echo FAIL" 2>/dev/null | tail -1 | sed 's/^/  发送: /'
  sleep 4

  echo
  echo "=== 5. 从 Jaeger API 查回来 ==="
  svc=$(kubectl -n $NS exec deploy/jaeger -c jaeger -- wget -qO- --timeout=5 http://127.0.0.1:16686/api/v3/services 2>/dev/null)
  echo "  services: ${svc:0:200}"
  echo "$svc" | grep -q 'jaeger-verify' && ok "服务名 jaeger-verify 已入库" || bad "没查到刚发的服务"

  tr=$(kubectl -n $NS exec deploy/jaeger -c jaeger -- wget -qO- --timeout=5 "http://127.0.0.1:16686/api/traces/${tid}" 2>/dev/null)
  echo "$tr" | grep -q 'verify-span' && ok "trace ${tid} 可查（span=verify-span）" || bad "trace 查不到"

  echo
  echo "=== 6. UI 入口 ==="
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 http://192.168.200.12:30686/ 2>/dev/null)
  echo "  http://192.168.200.12:30686/ -> ${code}"
  [ "$code" = "200" ] && ok "NodePort UI 可访问" || bad "NodePort UI 打不开"

  echo
  echo "=== 7. 自身指标 8888/metrics ==="
  n=$(kubectl -n $NS exec deploy/jaeger -c jaeger -- sh -c 'wget -qO- --timeout=3 http://127.0.0.1:8888/metrics 2>/dev/null | grep -c "^otelcol"' 2>/dev/null)
  echo "  otelcol_* 指标条数: ${n:-0}"
  [ "${n:-0}" -gt 10 ] && ok "指标正常暴露" || bad "指标异常"

  echo
  echo "=== 8. 重启后数据仍在（持久化实证）==="
  echo "  执行：kubectl -n tracing rollout restart deploy/jaeger  然后重查 trace"
  echo "  （脚本不自动重启，避免打断你的使用）"

  echo
  hr
  echo "验收结果：PASS=$pass  FAIL=$fail"
  [ $fail -eq 0 ] && echo "全部通过" || echo "有失败项，见上面 [FAIL]"
}

# --------------------------------------------------------------- status
do_status() {
  echo "=== 命名空间 ==="
  kubectl get ns $NS --no-headers 2>/dev/null || echo "  $NS 不存在"
  echo "=== 工作负载 ==="
  kubectl -n $NS get deploy,pod -o wide 2>/dev/null
  echo "=== Service ==="
  kubectl -n $NS get svc 2>/dev/null
  echo "=== PVC ==="
  kubectl -n $NS get pvc 2>/dev/null
  echo "=== 资源占用 ==="
  kubectl -n $NS top pod 2>/dev/null || echo "  metrics-server 未安装，用 kubectl -n $NS describe pod 看"
}

# ------------------------------------------------------------ uninstall
do_uninstall() {
  KEEP_DATA="${KEEP_DATA:-1}"
  echo "=== 卸载 Jaeger ==="
  kubectl -n $NS delete deploy/jaeger --ignore-not-found
  kubectl -n $NS delete svc/jaeger --ignore-not-found
  kubectl -n $NS delete cm/jaeger-config --ignore-not-found
  if [ "$KEEP_DATA" = "0" ]; then
    echo "  KEEP_DATA=0 → 连 PVC 一起删（数据不可恢复）"
    kubectl -n $NS delete pvc/jaeger-badger --ignore-not-found
    sleep 3
    kubectl delete ns $NS --ignore-not-found
  else
    echo "  KEEP_DATA=1 → 保留 PVC jaeger-badger，数据还在"
    echo "  想彻底清掉：kubectl -n $NS delete pvc/jaeger-badger && kubectl delete ns $NS"
  fi
  echo "完成"
}

case "${1:-install}" in
  check)     do_check ;;
  install)   do_install ;;
  verify)    do_verify ;;
  status)    do_status ;;
  uninstall) do_uninstall ;;
  *) echo "用法: bash $0 {check|install|verify|status|uninstall}"; exit 1 ;;
esac