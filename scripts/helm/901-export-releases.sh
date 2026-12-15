#!/bin/bash
# 901-export-releases.sh — 导出全部 helm release 的清单、values 与元数据
#
# 用途：chart 源码 / values 丢失时，先把「运行态事实」完整落盘，再谈恢复。
#       helm get manifest 是唯一可信的「当前状态」，任何 helm template 重渲染
#       都会让随机生成的 Secret 变掉，不能替代它。
#
# 用法：bash 901-export-releases.sh [输出目录]     默认 /root/helm-snapshots
set -u
OUT="${1:-/root/helm-snapshots}"
mkdir -p "$OUT"

printf "%-20s %-26s %12s %10s\n" "RELEASE" "NAMESPACE" "manifest" "values"
helm list -A --no-headers | while read -r name ns rest; do
  d="$OUT/$ns"
  mkdir -p "$d"
  helm get manifest "$name" -n "$ns" > "$d/$name.yaml" 2>/dev/null
  helm get values   "$name" -n "$ns" -o yaml > "$d/$name-values.yaml" 2>/dev/null
  helm get metadata "$name" -n "$ns" -o yaml > "$d/$name-meta.yaml" 2>/dev/null
  printf "%-20s %-26s %10s 行 %8s 行\n" \
    "$name" "$ns" "$(wc -l < "$d/$name.yaml")" "$(wc -l < "$d/$name-values.yaml")"
done

echo
echo "输出：$OUT/<namespace>/
  <release>.yaml             渲染后的完整清单（应急可直接 kubectl apply）
  <release>-values.yaml      安装时的用户 values（重建必需）
  <release>-meta.yaml        chart 名 / 版本 / 修订号"