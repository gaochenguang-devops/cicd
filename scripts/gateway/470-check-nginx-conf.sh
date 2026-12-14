#!/usr/bin/env bash
# 在网关 Pod 里对「待上线的 nginx.conf」做语法校验（nginx -t），通过后才滚动重启。
# 用法：bash scripts/gateway/470-check-nginx-conf.sh
# 前置：待校验的 ConfigMap 清单已在 /root/gateway/20-nginx-config.yaml
#
# 为什么要这步：nginx.conf 走 subPath 挂载，ConfigMap 更新不会进 Pod；
# 滚动重启时若语法有错，新 Pod 直接 CrashLoop，两个老 Pod 也被顶掉 → 全站入口中断。
# 先在现有 Pod 里用 -t 试跑一遍，把风险挡在 restart 之前。
set -euo pipefail

SRC=${1:-/root/gateway/20-nginx-config.yaml}
OUT=/tmp/nginx-check.conf

# 从 YAML 的 `  nginx.conf: |` 块里剥出裸 nginx 配置（去掉 YAML 的 4 空格缩进）
python3 - "$SRC" "$OUT" <<'PY'
import sys
src, out = sys.argv[1], sys.argv[2]
buf, on = [], False
for ln in open(src, encoding='utf-8').read().splitlines():
    if ln.startswith('  nginx.conf: |'):
        on = True
        continue
    if on:
        buf.append(ln[4:] if ln.startswith('    ') else ln.lstrip())
open(out, 'w', encoding='utf-8').write('\n'.join(buf) + '\n')
print(f'[extract] {len(buf)} lines -> {out}')
PY

POD=$(kubectl -n gateway get pod -l app=gateway -o jsonpath='{.items[0].metadata.name}')
echo "[check] pod=$POD"
kubectl cp "$OUT" "gateway/$POD:/tmp/nginx.conf" -c nginx >/dev/null
kubectl -n gateway exec "$POD" -c nginx -- nginx -t -c /tmp/nginx.conf -p /etc/nginx
echo "[ok] 语法通过，可以 apply + rollout restart"