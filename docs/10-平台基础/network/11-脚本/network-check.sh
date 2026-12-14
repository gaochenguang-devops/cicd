#!/usr/bin/env bash
# network —— 集群网络 / DNS / 入口连通性只读检查
# 用法：./network-check.sh [域名...]     默认检查全部 corp.local 站点
# 依赖：kubectl（可访问集群）、curl、getent。只读，不改任何资源。
set -u

VIP="${GATEWAY_VIP:-192.168.200.210}"
DOMAINS="${*:-jenkins.corp.local harbor.corp.local sonarqube.corp.local argocd.corp.local gitlab.corp.local grafana.corp.local kibana.corp.local prometheus.corp.local alertmanager.corp.local thanos.corp.local longhorn.corp.local kiali.corp.local jaeger.corp.local rancher.corp.local openproject.corp.local nexus.corp.local}"

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  \033[32mOK\033[0m   %s\n' "$*"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$*"; }

echo "== 1. CoreDNS 是否就绪 =="
READY=$(kubectl -n kube-system get ds coredns -o jsonpath='{.status.numberReady}/{.status.desiredNumberScheduled}' 2>/dev/null)
[ "$READY" = "2/2" ] || [ "${READY%/*}" = "${READY#*/}" ] && ok "CoreDNS ready=$READY" || bad "CoreDNS ready=$READY（副本不全）"

echo "== 2. Service 有端口但无 Endpoints（最常见的 502 根因）=="
EMPTY=0
while read -r ns name; do
  [ -z "$name" ] && continue
  EP=$(kubectl -n "$ns" get endpoints "$name" -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null)
  if [ -z "$EP" ]; then
    bad "无后端：$ns/$name"; EMPTY=$((EMPTY+1))
  fi
done < <(kubectl get svc -A -o jsonpath='{range .items[?(@.spec.type=="ClusterIP")]}{.metadata.namespace} {.metadata.name}{"\n"}{end}' | grep -Ev '(^kube-system |kubernetes$|^default )')
[ "$EMPTY" -eq 0 ] && ok "所有 ClusterIP Service 均有 Endpoints"

echo "== 3. 域名解析（应指向 VIP $VIP）=="
for d in $DOMAINS; do
  IP=$(getent hosts "$d" | awk '{print $1}' | head -1)
  case "$IP" in
    "$VIP") ok "$d -> $IP" ;;
    "")     bad "$d 无法解析（查 CoreDNS hosts / 宿主机 /etc/hosts）" ;;
    *)      bad "$d -> $IP（期望 $VIP）" ;;
  esac
done

echo "== 4. 入口 443 连通（TLS 握手 + HTTP 状态）=="
for d in $DOMAINS; do
  CODE=$(curl -k -s -o /dev/null -m 5 -w '%{http_code}' "https://$d/" 2>/dev/null)
  case "$CODE" in
    000) bad "$d 连接失败（gateway Pod / Service / VIP 漂移）" ;;
    401|403|200|302|301) ok "$d HTTP $CODE" ;;
    *)   bad "$d HTTP $CODE（看 gateway 日志与后端 Service）" ;;
  esac
done

echo "== 5. NodePort 残留（架构要求全部 ClusterIP）=="
NODEPORT=$(kubectl get svc -A -o jsonpath='{range .items[?(@.spec.type=="NodePort")]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}')
if [ -z "$NODEPORT" ]; then ok "无 NodePort Service"
else bad "存在 NodePort："$'\n'"$NODEPORT"; fi

echo
echo "结论：PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
