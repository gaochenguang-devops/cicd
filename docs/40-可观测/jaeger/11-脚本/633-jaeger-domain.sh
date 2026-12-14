#!/bin/bash
# 633-jaeger-domain.sh —— 给 Jaeger 挂上 https://jaeger.corp.local（复用 gateway 的通配符证书）
#
# 三个动作：
#   apply    备份 → 插 server 块 → 语法自检 → rollout restart → 验证
#   verify   只验证，不改动
#   rollback 从最近一次备份还原
#
# 为什么必须 rollout restart：
#   gateway 的 nginx.conf 是用 volumeMounts.subPath 挂进容器的。
#   subPath 挂载的本质是"把宿主机上的某个具体文件 bind mount 进来"，
#   它不参与 kubelet 的 ConfigMap 原子软链更新机制——
#   ConfigMap 改了、卷里的软链指向新目录了，但容器里 bind 住的还是老文件。
#   所以只改 CM 不重启，nginx 看到的永远是旧的（这个坑上一轮踩过）。
#
# 用法：
#   bash 633-jaeger-domain.sh apply
#   bash 633-jaeger-domain.sh verify
#   bash 633-jaeger-domain.sh rollback [备份文件]
set -uo pipefail
cd "$(dirname "$0")" 2>/dev/null || true

DOMAIN=jaeger.corp.local
VIP=192.168.200.210
NS_GW=gateway
BK_DIR=/root/jaeger-domain-backup

hr() { printf '%.0s-' {1..72}; echo; }

need_tools() {
  command -v kubectl >/dev/null || { echo "kubectl 不存在"; exit 1; }
  command -v python3 >/dev/null || { echo "python3 不存在"; exit 1; }
}

do_apply() {
  need_tools
  mkdir -p "$BK_DIR"
  local ts; ts=$(date +%Y%m%d-%H%M%S)
  local bk="$BK_DIR/nginx-conf-$ts.yaml"

  echo "=== 1. 备份现有 ConfigMap ==="
  kubectl -n $NS_GW get cm gateway-nginx-conf -o yaml > "$bk"
  echo "  $bk  ($(wc -c <"$bk") 字节)"

  echo
  echo "=== 2. 插入 server 块 ==="
  local py
  py=$(dirname "$0")/632-add-jaeger-vhost.py
  [ -f "$py" ] || py=/root/gw-scripts/632-add-jaeger-vhost.py
  [ -f "$py" ] || { echo "  [FAIL] 找不到 632-add-jaeger-vhost.py"; exit 1; }

  if kubectl -n $NS_GW get cm gateway-nginx-conf -o jsonpath='{.data.nginx\.conf}' \
       | grep -q "server_name ${DOMAIN};"; then
    # 已经插过了（上次跑到一半失败也会停在这个状态）：不再动 CM，
    # 直接把 CM 现有内容导出成待自检文件，继续往后走
    echo "  CM 里已有 ${DOMAIN}，跳过插入"
    kubectl -n $NS_GW get cm gateway-nginx-conf -o jsonpath='{.data.nginx\.conf}' > /tmp/nginx.conf.new
    echo "  已导出 /tmp/nginx.conf.new ($(wc -c </tmp/nginx.conf.new) 字节)"
  else
    python3 "$py" || exit 1

    echo
    echo "=== 3. 写回 ConfigMap ==="
    kubectl -n $NS_GW create cm gateway-nginx-conf \
      --from-file=nginx.conf=/tmp/nginx.conf.new \
      --dry-run=client -o yaml | kubectl apply -f -
    echo "  新 CM 大小: $(kubectl -n $NS_GW get cm gateway-nginx-conf -o jsonpath='{.data.nginx\.conf}' | wc -c) 字节"
  fi

  echo
  echo "=== 4. 启动一个临时 nginx 做语法自检（不影响线上）==="
  # 用同一个镜像、同一份配置跑一次 nginx -t，配置写错了在这一步就能发现。
  # 注意：必须把 gateway 的三个卷（conf / tls / auth）都挂上——
  #       nginx -t 会真的去 fopen 证书文件，只挂 conf 会报
  #       "cannot load certificate /etc/nginx/tls/tls.crt: No such file or directory"，
  #       那不是配置错，是自检环境缺件。
  kubectl -n $NS_GW delete pod jaeger-conf-test --ignore-not-found >/dev/null 2>&1
  cat <<EOF | kubectl apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: jaeger-conf-test
  namespace: $NS_GW
spec:
  restartPolicy: Never
  containers:
    - name: t
      image: 192.168.200.12:30090/library/nginx:1.27-alpine
      command: ["nginx","-t","-c","/etc/nginx/nginx.conf"]
      volumeMounts:
        - name: conf
          mountPath: /etc/nginx/nginx.conf
          subPath: nginx.conf
        - name: tls
          mountPath: /etc/nginx/tls
        - name: auth
          mountPath: /etc/nginx/auth
  volumes:
    - name: conf
      configMap:
        name: gateway-nginx-conf
    - name: tls
      secret:
        secretName: gateway-tls
    - name: auth
      secret:
        secretName: gateway-basic-auth
EOF
  sleep 6
  echo "  --- nginx -t 输出 ---"
  kubectl -n $NS_GW logs jaeger-conf-test 2>&1 | sed 's/^/    /'
  if kubectl -n $NS_GW logs jaeger-conf-test 2>&1 | grep -q "syntax is ok"; then
    echo "  语法通过"
  else
    echo "  [FAIL] 语法不通过，回滚：bash $0 rollback $bk"
    exit 1
  fi
  kubectl -n $NS_GW delete pod jaeger-conf-test --ignore-not-found >/dev/null 2>&1

  echo
  echo "=== 5. rollout restart（subPath 挂载必须重启才生效）==="
  kubectl -n $NS_GW rollout restart deploy/gateway
  kubectl -n $NS_GW rollout status deploy/gateway --timeout=180s

  echo
  echo "=== 6. 验证 ==="
  do_verify
}

do_verify() {
  echo "=== 1. ConfigMap 里有这个站点 ==="
  kubectl -n $NS_GW get cm gateway-nginx-conf -o jsonpath='{.data.nginx\.conf}' \
    | grep -c "server_name ${DOMAIN};" | sed 's/^/  出现次数: /'

  echo
  echo "=== 2. Pod 里的配置文件真的更新了（不是 subPath 老文件）==="
  kubectl -n $NS_GW exec deploy/gateway -- grep -c "server_name ${DOMAIN};" /etc/nginx/nginx.conf 2>/dev/null \
    | sed 's/^/  容器内出现次数: /'

  echo
  echo "=== 3. HTTPS 直连 VIP ==="
  code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 \
    --resolve "${DOMAIN}:443:${VIP}" "https://${DOMAIN}/" 2>/dev/null)
  echo "  https://${DOMAIN}/  -> ${code}"
  [ "$code" = "200" ] && echo "  OK" || echo "  [FAIL]"

  echo
  echo "=== 4. 健康检查端点 ==="
  h=$(curl -sk --max-time 5 --resolve "${DOMAIN}:443:${VIP}" "https://${DOMAIN}/healthz" 2>/dev/null)
  echo "  /healthz -> ${h:-无响应}"

  echo
  echo "=== 5. API 通不通（走域名打 Jaeger 的查询接口）==="
  api=$(curl -sk --max-time 10 --resolve "${DOMAIN}:443:${VIP}" "https://${DOMAIN}/api/v3/services" 2>/dev/null)
  echo "  /api/v3/services -> ${api:0:150}"

  echo
  echo "=== 6. 证书 SAN 是否覆盖本域名 ==="
  echo | openssl s_client -connect ${VIP}:443 -servername ${DOMAIN} 2>/dev/null \
    | openssl x509 -noout -text 2>/dev/null | grep -A1 "Subject Alternative Name" | tail -1 | sed 's/^/  /'
}

do_rollback() {
  local bk="${1:-}"
  if [ -z "$bk" ]; then
    bk=$(ls -t "$BK_DIR"/nginx-conf-*.yaml 2>/dev/null | head -1)
  fi
  [ -f "$bk" ] || { echo "没有可用的备份（$BK_DIR）"; exit 1; }
  echo "从 $bk 还原"
  kubectl apply -f "$bk"
  kubectl -n $NS_GW rollout restart deploy/gateway
  kubectl -n $NS_GW rollout status deploy/gateway --timeout=180s
  echo "已回滚"
}

case "${1:-apply}" in
  apply)    do_apply ;;
  verify)   do_verify ;;
  rollback) do_rollback "${2:-}" ;;
  *) echo "用法: bash $0 {apply|verify|rollback [备份文件]}"; exit 1 ;;
esac