#!/usr/bin/env bash
# 806-check-certs.sh —— 检查全网格 sidecar 证书剩余时间，判定轮换是否正常
#
# 用途：一眼看出哪些 sidecar 的证书轮换停了（正常 12~24 小时，异常会一路衰减到过期）
# 用法：bash 806-check-certs.sh [告警阈值小时，默认 6]
# 前置：kubectl 可访问集群；monitoring 命名空间有 prometheus
set -uo pipefail

WARN_H=${1:-6}
PROM_NS=${PROM_NS:-monitoring}
TMP=/tmp/_istio_certs.json

POD=$(kubectl -n "$PROM_NS" get pods --no-headers 2>/dev/null | grep '^prometheus-' | awk '{print $1}' | head -1)
if [ -z "${POD:-}" ]; then
  echo "[ERR] 在 ${PROM_NS} 找不到 prometheus pod" >&2
  exit 1
fi

echo "== 采集 istio_agent_cert_expiry_seconds（via ${POD}）=="
kubectl -n "$PROM_NS" exec "$POD" -c prometheus -- \
  wget -qO- --post-data='query=istio_agent_cert_expiry_seconds' \
  http://127.0.0.1:9090/api/v1/query > "$TMP" 2>/dev/null

python3 - "$WARN_H" "$TMP" <<'PY'
import json, sys
warn_h, path = float(sys.argv[1]), sys.argv[2]
try:
    rs = json.load(open(path))['data']['result']
except Exception:
    print("[ERR] Prometheus 返回无法解析"); sys.exit(1)
if not rs:
    print("[WARN] 没有任何 sidecar 上报证书指标"); sys.exit(0)
rs.sort(key=lambda x: float(x['value'][1]))
bad = []
print()
print("%-12s %-46s %10s  %s" % ("NAMESPACE", "POD", "剩余(h)", "判定"))
print("-" * 86)
for x in rs:
    m, v = x['metric'], float(x['value'][1]) / 3600.0
    if v <= 0:
        tag = "已过期"
    elif v <= warn_h:
        tag = "轮换停滞"
    elif v <= 12:
        tag = "偏晚"
    else:
        tag = "正常"
    if v <= warn_h:
        bad.append((m.get('namespace', '-'), m.get('pod', '-'), v))
    print("%-12s %-46s %10.2f  %s" % (m.get('namespace', '-'), m.get('pod', '-'), v, tag))
print()
print("判定口径：TTL 24h，正常在剩余 12h 左右完成轮换；低于 %.0fh 视为停滞；小于等于 0 已过期。" % warn_h)
print("异常数量：%d / %d" % (len(bad), len(rs)))
if not bad:
    print("结论：全部正常，无需处理。")
    sys.exit(0)
print()
print("异常清单：")
for ns, pod, v in bad:
    print("  - %s/%s  剩余 %.2fh" % (ns, pod, v))
print()
print("下一步：")
print("  1) 看 istiod 有没有在签发（0 = sidecar 没请求，不是被拒绝）：")
print("     kubectl -n monitoring exec deploy/prometheus -c prometheus -- \\")
print("       wget -qO- --post-data='query=increase(citadel_server_csr_count[1h])' \\")
print("       http://127.0.0.1:9090/api/v1/query")
print("  2) 为 0 → 重建这些 sidecar：bash 807-rebuild-stalled-sidecars.sh")
print("  3) 不为 0 → 查签发失败：kubectl -n istio-system logs deploy/istiod | grep -i csr")
PY
rm -f "$TMP"