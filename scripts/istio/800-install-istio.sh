#!/bin/bash
# 800-install-istio.sh —— 单节点 K8s 安装 Istio（1.31.x）
#
# 版本约束（本集群实测，别再试错）：
#   K8s v1.32.13
#   Istio 1.32.1 → istioctl x precheck 直接报 IST0142：minimum version 1.33
#   Istio 1.31.5 → precheck 干净通过
# 所以这里固定 1.31.5。升级 K8s 到 1.33+ 之前不要往上跳。
#
# 用法：
#   bash 800-install-istio.sh            # 安装
#   FORCE=1 bash 800-install-istio.sh    # 已安装时强制覆盖
set -uo pipefail

VER="${ISTIO_VER:-1.31.5}"
VALS="${VALS:-/tmp/istio-values.yaml}"
PKG="/tmp/istioctl-${VER}.tar.gz"
BIN="/usr/local/bin/istioctl"

echo "=== 0. 前置检查 ==="
kubectl version --short 2>/dev/null | sed 's/^/  /' || kubectl version 2>/dev/null | head -3 | sed 's/^/  /'
KVER=$(kubectl version -o json 2>/dev/null | python3 -c "import json,sys;print(json.load(sys.stdin)['serverVersion']['gitVersion'])" 2>/dev/null)
echo "  K8s server: ${KVER:-未知}"
echo "  helm: $(helm version --short 2>/dev/null || echo '未安装（Istio 不需要 helm，用 istioctl）')"
echo "  内存: $(free -g | awk '/^Mem:/{print $2"G 总 / "$7"G 可用"}')"
echo "  磁盘 /: $(df -h / | awk 'NR==2{print $4" 可用"}')"

if [ "${FORCE:-0}" != "1" ] && kubectl -n istio-system get deploy istiod >/dev/null 2>&1; then
  echo
  echo "  [SKIP] istio-system 下已有 istiod。要强制覆盖请加 FORCE=1"
  $BIN version 2>/dev/null | sed 's/^/  /'
  exit 0
fi

echo
echo "=== 1. 下载 istioctl ${VER} ==="
if [ ! -x "$BIN" ] || ! "$BIN" version --remote=false 2>/dev/null | grep -q "$VER"; then
  if [ ! -f "$PKG" ]; then
    curl -sSL -o "$PKG" "https://github.com/istio/istio/releases/download/${VER}/istioctl-${VER}-linux-amd64.tar.gz" \
      || { echo "  [FAIL] 下载失败，检查出网或改镜像源"; exit 1; }
  fi
  rm -rf /tmp/i-${VER} && mkdir -p /tmp/i-${VER}
  tar -xzf "$PKG" -C /tmp/i-${VER}
  install -m 0755 /tmp/i-${VER}/istioctl "$BIN"
  echo "  已安装到 $BIN"
else
  echo "  已存在同版本，跳过下载"
fi
"$BIN" version --remote=false | sed 's/^/  /'

echo
echo "=== 2. 集群预检查（版本不匹配会在这里被拦住） ==="
if ! "$BIN" x precheck 2>&1 | tee /tmp/precheck.log | sed 's/^/  /'; then
  echo "  [FAIL] precheck 未通过，常见原因："
  echo "    IST0142 K8s 版本低于 Istio 最低要求 → 降 Istio 版本，别硬装"
  echo "    IST0109 CNI 冲突 / PSP 缺失 → 本环境不会出现"
  exit 1
fi

echo
echo "=== 3. 准备安装配置 ==="
if [ ! -f "$VALS" ]; then
  echo "  [FAIL] 找不到 $VALS"
  echo "  从仓库取：manifests/istio/00-istiooperator.yaml"
  exit 1
fi
python3 -c "import yaml,sys;d=yaml.safe_load(open('$VALS'));print('  profile:',d['spec']['profile'],'| 网关:',[g['name'] for g in d['spec']['components']['ingressGateways']])" 2>/dev/null \
  || { echo "  [FAIL] 配置文件不是合法 YAML"; exit 1; }

echo
echo "=== 4. 安装（约 5 秒，镜像已在节点缓存） ==="
START=$(date +%s)
"$BIN" install -y -f "$VALS" 2>&1 | sed 's/^/  /'
echo "  耗时: $(( $(date +%s) - START ))s"

echo
echo "=== 5. 等待控制面就绪 ==="
kubectl -n istio-system rollout status deploy/istiod --timeout=240s 2>&1 | sed 's/^/  /'
kubectl -n istio-system rollout status deploy/istio-ingressgateway --timeout=240s 2>&1 | sed 's/^/  /'

echo
echo "=== 6. 结果 ==="
kubectl -n istio-system get pods -o wide | sed 's/^/  /'
echo "  --- 网关 Service ---"
kubectl -n istio-system get svc istio-ingressgateway | sed 's/^/  /'
IP=$(kubectl -n istio-system get svc istio-ingressgateway -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null)
echo "  网关 VIP: ${IP:-<pending，检查 MetalLB>}"

echo
"$BIN" version | sed 's/^/  /'
echo
echo "=== 完成 ==="
echo "  下一步: bash 801-enable-injection.sh dev-app"