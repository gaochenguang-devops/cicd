#!/usr/bin/env bash
# 由 gateway/nginx.conf（唯一源）生成 manifests/gateway/20-nginx-config.yaml（派生文件）
#
# 为什么需要它：仓库里曾同时存在两份 gateway 配置副本，改一份忘一份就会漂移
# （2026-12-13 实测：manifests 版 18 个 server_name，gateway/nginx.conf 与集群都是 22 个）。
# 约定：gateway/nginx.conf 是唯一可手改的源；manifests 那份一律由本脚本生成，不要手改。
#
# 用法：
#   bash scripts/gateway/448-gen-configmap.sh            # 生成
#   bash scripts/gateway/448-gen-configmap.sh --check    # 只检查是否一致，不一致 exit 1
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
src="$root/gateway/nginx.conf"
out="$root/manifests/gateway/20-nginx-config.yaml"

[ -f "$src" ] || { echo "missing source: $src" >&2; exit 2; }

tmp="$(mktemp)"
{
  echo "# 本文件由 scripts/gateway/448-gen-configmap.sh 从 gateway/nginx.conf 生成，请勿手改。"
  echo "# 改配置 -> 改 gateway/nginx.conf -> 跑该脚本 -> kubectl apply/diff"
  echo "apiVersion: v1"
  echo "kind: ConfigMap"
  echo "metadata:"
  echo "  name: gateway-nginx-conf"
  echo "  namespace: gateway"
  echo "data:"
  echo "  nginx.conf: |"
  sed -e 's/^/    /' -e 's/^    $//' "$src"
} > "$tmp"

if [ "${1:-}" = "--check" ]; then
  if diff -q "$tmp" "$out" >/dev/null 2>&1; then
    echo "OK: $out 与源一致"
    rm -f "$tmp"
    exit 0
  fi
  echo "DRIFT: $out 与 gateway/nginx.conf 不一致，跑一次本脚本即可修复" >&2
  diff -u "$out" "$tmp" | head -40 >&2 || true
  rm -f "$tmp"
  exit 1
fi

mv "$tmp" "$out"
echo "generated: $out  ($(wc -l < "$out") lines, $(grep -c server_name "$out") 处 server_name)"
