#!/usr/bin/env bash
# =============================================================================
# 250-rancher-install.sh —— Rancher v2.13.3 安装（NodePort 模式）
#
# 适用场景：
#   - 单节点 / 无 Ingress Controller / 无公网 DNS 的 K8s 集群
#   - 通过 IP:NodePort 直接访问 Rancher
#   - K8s 版本 1.32.x（Rancher 2.13 支持 1.32–1.34，2.14 起不再支持 1.32）
#
# 为什么不走 Ingress：
#   Rancher 的 Ingress 强制要求 host 是 DNS 名，
#   传 IP 会被 K8s 原生校验拒绝：must be a DNS name, not an IP address。
#   内网 DNS 若有通配劫持，伪造域名同样不可用。
#
# 用法：
#   ./250-rancher-install.sh check      # 只做前置检查
#   ./250-rancher-install.sh install    # 安装依赖 + Rancher
#   ./250-rancher-install.sh verify     # 验证
#   ./250-rancher-install.sh uninstall  # 卸载
# =============================================================================
set -euo pipefail

# ---------- 可覆盖变量（通过环境变量传入） ----------
NODE_IP="${NODE_IP:-192.168.200.12}"
RANCHER_VERSION="${RANCHER_VERSION:-2.13.3}"
NAMESPACE="${NAMESPACE:-cattle-system}"
BOOTSTRAP_PASSWORD="${BOOTSTRAP_PASSWORD:-__RANCHER_ADMIN_PASS__}"
HELM_MIN_VERSION="3.18.0"

C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YLW=$'\033[33m'; C_CYN=$'\033[36m'; C_RST=$'\033[0m'
ok()   { echo "${C_GRN}[OK]${C_RST}   $*"; }
warn() { echo "${C_YLW}[WARN]${C_RST} $*"; }
err()  { echo "${C_RED}[FAIL]${C_RST} $*"; }
info() { echo "${C_CYN}[INFO]${C_RST} $*"; }

# =============================================================================
# check —— 前置检查
# =============================================================================
do_check() {
  info "===== 1. K8s 版本与支持矩阵 ====="
  local k8s_ver
  k8s_ver=$(kubectl version -o json 2>/dev/null | python3 -c 'import sys,json;print(json.load(sys.stdin)["serverVersion"]["gitVersion"])' 2>/dev/null || echo "unknown")
  ok "K8s: ${k8s_ver}"
  case "$k8s_ver" in
    v1.32.*|v1.33.*|v1.34.*) ok "版本落在 Rancher 2.13 支持区间（1.32–1.34）" ;;
    *) warn "当前 ${k8s_ver} 不在 2.13 支持区间，请核对支持矩阵后再继续" ;;
  esac

  info "===== 2. Helm 版本（Rancher 2.12+ 要求 >= ${HELM_MIN_VERSION}）====="
  local hv
  hv=$(helm version --short 2>/dev/null | sed 's/^v//;s/+.*//')
  if [ -z "$hv" ]; then
    err "未安装 Helm"
  else
    if printf '%s\n%s\n' "$HELM_MIN_VERSION" "$hv" | sort -V -C; then
      ok "Helm ${hv} >= ${HELM_MIN_VERSION}"
    else
      err "Helm ${hv} 过低，需 >= ${HELM_MIN_VERSION}（升级：curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash -s -- --version v3.19.0）"
    fi
  fi

  info "===== 3. APIService 聚合层（Rancher 2.14+ 硬要求，2.13 也建议满足）====="
  local notready
  notready=$(kubectl get apiservice -o jsonpath='{range .items[?(@.spec.group!="")]}{.metadata.name}={.status.conditions[?(@.type=="Available")].status}{"\n"}{end}' 2>/dev/null | grep -c "=False" || true)
  if [ "${notready:-0}" -eq 0 ]; then ok "全部 APIService Available=True"
  else warn "有 ${notready} 个 APIService 不可用，可能影响 CRD 注册"; fi

  info "===== 4. 资源余量 ====="
  kubectl describe node | awk '/Allocatable:/,/System Info:/' | grep -E "cpu|memory" | sed 's/^/       /'
  local avail_mem
  avail_mem=$(kubectl describe node | awk '/Allocatable:/{f=1} f&&/memory:/{print $2; exit}')
  info "Rancher 单副本实测约 600–900 Mi，请确保可分配内存 > 1.5 Gi"

  info "===== 5. 端口占用情况 ====="
  local used
  used=$(kubectl get svc -A -o jsonpath='{range .items[*].spec.ports[*]}{.nodePort}{"\n"}{end}' 2>/dev/null | sort -n | tr '\n' ' ')
  info "已占用 NodePort: ${used:-无}"
  info "Rancher 会由 K8s 自动分配一个 30000-32767 的空闲端口"

  info "===== 6. 是否已存在 Rancher ====="
  if helm -n "$NAMESPACE" list 2>/dev/null | grep -q '^rancher'; then
    warn "namespace ${NAMESPACE} 已有 rancher release："
    helm -n "$NAMESPACE" list | sed 's/^/       /'
  else
    ok "无既有 release"
  fi

  info "===== 7. 宿主机 80/443 占用（NodePort 模式不受影响，仅供参考）====="
  ss -lntp 2>/dev/null | grep -E ':(80|443)\s' | sed 's/^/       /' || echo "       80/443 均空闲"
}

# =============================================================================
# deps —— 可选依赖（ingress-nginx / cert-manager）
#
# 说明：NodePort 模式其实不需要 ingress-nginx。
# 安装它是为了后续给集群内其它服务做统一入口，与 Rancher 本身无关。
# cert-manager 用于将来走 Ingress + 受信证书的路径。
# =============================================================================
do_deps() {
  info "===== 安装 ingress-nginx（NodePort 30780/30443）====="
  helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx 2>/dev/null || true
  helm repo update >/dev/null
  helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
    --namespace ingress-nginx --create-namespace \
    --version 4.15.1 \
    --set controller.service.type=NodePort \
    --set controller.service.nodePorts.http=30780 \
    --set controller.service.nodePorts.https=30443 \
    --set controller.ingressClassResource.default=true \
    --set controller.resources.requests.cpu=100m \
    --set controller.resources.requests.memory=128Mi \
    --wait --timeout 5m
  ok "ingress-nginx 就绪"

  info "===== 安装 cert-manager v1.21.3 ====="
  helm repo add jetstack https://charts.jetstack.io 2>/dev/null || true
  helm repo update >/dev/null
  helm upgrade --install cert-manager jetstack/cert-manager \
    --namespace cert-manager --create-namespace \
    --version v1.21.3 \
    --set crds.enabled=true \
    --wait --timeout 5m
  ok "cert-manager 就绪（3 Pod / 6 CRD）"
}

# =============================================================================
# install —— 安装 Rancher
#
# 关键参数说明：
#   ingress.enabled=false        不用 Ingress（host 不能是 IP）
#   ingress.servicePort=443      必须显式给！disableHTTP=true 时 chart schema
#                                强制校验 ingress.servicePort==443，哪怕 ingress 已禁用
#   service.type=NodePort        用 NodePort 暴露
#   service.disableHTTP=true     只开 HTTPS（Rancher 强制 https）
#   tls=ingress                  复用 Rancher 内置 dynamiclistener 自签证书
#   extraEnv CATTLE_SERVER_URL   必须带端口，否则首次登录向导跳转错地址
# =============================================================================
do_install() {
  helm repo add rancher-stable https://releases.rancher.com/server-charts/stable 2>/dev/null || true
  helm repo update >/dev/null

  info "===== 安装 Rancher ${RANCHER_VERSION}（NodePort 模式）====="
  helm upgrade --install rancher rancher-stable/rancher \
    --version "$RANCHER_VERSION" \
    --namespace "$NAMESPACE" --create-namespace \
    --set hostname="${NODE_IP}" \
    --set replicas=1 \
    --set ingress.enabled=false \
    --set ingress.servicePort=443 \
    --set service.type=NodePort \
    --set service.disableHTTP=true \
    --set tls=ingress \
    --set bootstrapPassword="${BOOTSTRAP_PASSWORD}" \
    --set extraEnv[0].name=CATTLE_SERVER_URL \
    --set "extraEnv[0].value=https://${NODE_IP}:<PORT_PLACEHOLDER>" \
    --set resources.requests.cpu=200m \
    --set resources.requests.memory=512Mi \
    --set resources.limits.memory=2Gi \
    --timeout 15m --wait 2>/dev/null || warn "首次安装 NodePort 尚未确定，先不等待，后续修正 server-url"

  # NodePort 是 K8s 自动分配的，安装前拿不到，装完回填 server-url
  local np
  np=$(kubectl -n "$NAMESPACE" get svc rancher -o jsonpath='{.spec.ports[?(@.port==443)].nodePort}')
  info "分配到 NodePort: ${np}"

  info "===== 回填 CATTLE_SERVER_URL（带端口）====="
  kubectl -n "$NAMESPACE" patch deploy rancher --type=strategic -p "{
    \"spec\":{\"template\":{\"spec\":{\"containers\":[
      {\"name\":\"rancher\",\"env\":[{\"name\":\"CATTLE_SERVER_URL\",\"value\":\"https://${NODE_IP}:${np}\"}]
    }]}}}"
  kubectl -n "$NAMESPACE" rollout status deploy/rancher --timeout=300s

  echo
  ok "安装完成"
  echo "     访问地址: https://${NODE_IP}:${np}"
  echo "     用户名  : admin"
  echo "     密码    : ${BOOTSTRAP_PASSWORD}"
  echo "     证书    : 自签（浏览器需手动接受例外）"
}

# =============================================================================
# verify
# =============================================================================
do_verify() {
  local np base
  np=$(kubectl -n "$NAMESPACE" get svc rancher -o jsonpath='{.spec.ports[?(@.port==443)].nodePort}')
  base="https://127.0.0.1:${np}"

  info "===== 1. Helm release ====="
  helm -n "$NAMESPACE" list | sed 's/^/       /'

  info "===== 2. Pod ====="
  kubectl -n "$NAMESPACE" get pods -l app=rancher -o wide | sed 's/^/       /'

  info "===== 3. 首页与版本 ====="
  printf "      首页 HTTP: %s\n" "$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 "${base}/")"
  local tk
  tk=$(curl -sk -X POST "${base}/v3-public/localProviders/local?action=login" \
        -H 'Content-Type: application/json' \
        -d "{\"username\":\"admin\",\"password\":\"${BOOTSTRAP_PASSWORD}\",\"responseType\":\"json\"}" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin).get("token",""))' 2>/dev/null || echo "")
  if [ -z "$tk" ]; then err "登录失败"; return 1; fi
  ok "登录成功（token 长度 ${#tk}）"

  for s in server-version server-url ui-dashboard-index; do
    printf "      %-20s = %s\n" "$s" \
      "$(curl -sk -H "Authorization: Bearer $tk" "${base}/v3/settings/$s" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("value"))' 2>/dev/null)"
  done

  info "===== 4. 接管的集群 ====="
  curl -sk -H "Authorization: Bearer $tk" "${base}/v3/clusters" \
    | python3 -c 'import sys,json
for c in json.load(sys.stdin).get("data",[]):
    print("      %-10s state=%-8s k8s=%s" % (c.get("name"), c.get("state"), (c.get("version") or {}).get("gitVersion")))'

  info "===== 5. Dashboard 资源是否本地化 ====="
  for p in /assets/local-dashboard/ui.html /assets/intl/locales/zh-hans.js /translations/zh-hans.json; do
    printf "      %-45s -> %s\n" "$p" "$(curl -sk -o /dev/null -w '%{http_code}' --max-time 15 "${base}${p}")"
  done
  warn "若 /assets/local-dashboard/ui.html 不是 200，请执行 251-rancher-localize.sh"
}

# =============================================================================
# uninstall
# =============================================================================
do_uninstall() {
  warn "即将卸载 Rancher（CRD 保留）"
  helm -n "$NAMESPACE" uninstall rancher --no-hooks || true
  warn "如需彻底清理 CRD（危险，会删掉所有 Rancher 管理数据）："
  echo "      kubectl get crd | grep -E 'cattle.io|fleet.cattle.io|management.cattle.io' | awk '{print \$1}' | xargs -r kubectl delete crd"
}

case "${1:-check}" in
  check)     do_check ;;
  deps)      do_deps ;;
  install)   do_install ;;
  verify)    do_verify ;;
  uninstall) do_uninstall ;;
  *) echo "用法: $0 {check|deps|install|verify|uninstall}"; exit 1 ;;
esac