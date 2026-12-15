#!/usr/bin/env bash
# 807-rebuild-stalled-sidecars.sh —— 重建证书轮换停滞的 sidecar Pod
#
# 原理：pilot-agent 的 SDS 连接一旦半开就不会自愈（xDS 照常同步、证书却不再续期），
#       只有新进程才会重新建连拿证书。重建 Pod 是最小代价的恢复手段。
# 用法：bash 807-rebuild-stalled-sidecars.sh [阈值小时，默认 6] [--dry-run]
# 风险：Pod 会短暂不可用；裸 Pod（无 controller）删除后不会重建，脚本会跳过并提示。
set -uo pipefail

WARN_H=${1:-6}
DRY=${2:-}
PROM_NS=${PROM_NS:-monitoring}
TMP=/tmp/_istio_certs.json

POD=$(kubectl -n "$PROM_NS" get pods --no-headers 2>/dev/null | grep '^prometheus-' | awk '{print $1}' | head -1)
if [ -z "${POD:-}" ]; then
  echo "[ERR] 在 ${PROM_NS} 找不到 prometheus pod" >&2
  exit 1
fi

kubectl -n "$PROM_NS" exec "$POD" -c prometheus -- \
  wget -qO- --post-data='query=istio_agent_cert_expiry_seconds' \
  http://127.0.0.1:9090/api/v1/query > "$TMP" 2>/dev/null

LIST=$(python3 - "$WARN_H" "$TMP" <<'PY'
import json, sys
warn_h, path = float(sys.argv[1]), sys.argv[2]
try:
    rs = json.load(open(path))['data']['result']
except Exception:
    sys.exit(0)
for x in rs:
    v = float(x['value'][1]) / 3600.0
    if v <= warn_h:
        m = x['metric']
        print("%s|%s|%.2f" % (m.get('namespace', '-'), m.get('pod', '-'), v))
PY
)
rm -f "$TMP"

if [ -z "${LIST:-}" ]; then
  echo "没有剩余低于 ${WARN_H}h 的 sidecar，无需重建。"
  exit 0
fi

echo "待重建 sidecar："
echo "$LIST" | while IFS='|' read -r ns pod v; do echo "  - $ns/$pod  剩余 ${v}h"; done
echo

echo "$LIST" | while IFS='|' read -r ns pod v; do
  owner=$(kubectl -n "$ns" get pod "$pod" -o jsonpath='{.metadata.ownerReferences[0].kind}' 2>/dev/null)
  if [ -z "${owner:-}" ]; then
    echo "  [跳过] $ns/$pod 是裸 Pod（无 controller），删除后不会重建，请人工处理"
    continue
  fi
  if [ "$DRY" = "--dry-run" ]; then
    echo "  [dry-run] 将删除 $ns/$pod（owner=$owner）"
  else
    echo "  [重建] $ns/$pod（owner=$owner）"
    kubectl -n "$ns" delete pod "$pod" --wait=false >/dev/null 2>&1 \
      && echo "    已提交，Pod 重建后会拿到新证书" \
      || echo "    删除失败，请手动处理"
  fi
done

if [ "$DRY" != "--dry-run" ]; then
  echo
  echo "已提交重建。等 60 秒后复查：bash 806-check-certs.sh"
  echo "注意：如果命名空间开了 ResourceQuota，重建期间可能因 maxSurge 超配额失败，"
  echo "      解决办法是先 scale 到 0 再 scale 回 1，或临时放宽 limits.cpu。"
fi