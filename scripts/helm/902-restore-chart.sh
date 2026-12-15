#!/bin/bash
# 902-restore-chart.sh — 由运行中的 release 反查并还原 chart 源码
#
# 优先级：本地 Helm 缓存 tgz → 指定 REPO_URL 在线拉取 → 打印手工命令
# 用法：  bash 902-restore-chart.sh <release> <namespace> [输出目录]
# 例：    bash 902-restore-chart.sh harbor harbor
# 在线兜底：REPO_URL=https://helm.goharbor.io bash 902-restore-chart.sh harbor harbor
set -u
REL="${1:?用法: bash 902-restore-chart.sh <release> <namespace> [输出目录]}"
NS="${2:?缺少 namespace}"
OUT="${3:-/root/helm-snapshots/$NS/$REL}"

META=$(helm get metadata "$REL" -n "$NS" -o json 2>/dev/null) \
  || { echo "读不到 release：$REL -n $NS"; exit 1; }
CHART=$(printf '%s' "$META" | sed -n 's/.*"chart":"\([^"]*\)".*/\1/p')
VER=$(printf '%s' "$META" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')
echo "release=$REL  namespace=$NS  chart=$CHART  version=$VER"

mkdir -p "$OUT/chart"
CACHE="$HOME/.cache/helm/repository/$CHART-$VER.tgz"
if [ -f "$CACHE" ]; then
  tar -xzf "$CACHE" -C "$OUT/chart"
  echo "chart 源码：从本地缓存还原（$CACHE）"
elif [ -n "${REPO_URL:-}" ]; then
  helm pull "$CHART" --version "$VER" --repo "$REPO_URL" --untar --untardir "$OUT/chart"
  echo "chart 源码：已从 $REPO_URL 拉取"
else
  echo "本地缓存没有 $CACHE，也未提供 REPO_URL"
  echo "手工补一步：helm pull <仓库名>/$CHART --version $VER --untar --untardir $OUT/chart"
fi

helm get manifest "$REL" -n "$NS" > "$OUT/rendered.yaml"
helm get values   "$REL" -n "$NS" -o yaml > "$OUT/values.yaml"

echo
echo "已生成："
echo "  $OUT/chart/$CHART/     chart 源码（Chart.yaml + values.yaml + templates/）"
echo "  $OUT/values.yaml       线上用户 values"
echo "  $OUT/rendered.yaml     线上渲染结果（唯一可信的当前状态）"
echo
echo "重建前必读：chart 里用 randAlphaNum / genCA / genSignedCert 生成的字段每次渲染都会变"
echo "（TLS 私钥、CSRF_KEY、JOBSERVICE_SECRET、REGISTRY_HTTP_SECRET、REGISTRY_HTPASSWD）。"
echo "重装后必须用 rendered.yaml 里的 Secret 覆盖新装的，否则组件之间认证失败。"