#!/usr/bin/env bash
# 703-thanos-verify.sh —— Thanos 链路验收（在服务器上执行，不需要 curl 进 Pod）
# 用法：python scripts/tools/ssh_exec.py --script scripts/monitoring/703-thanos-verify.sh --timeout 240
set -uo pipefail

Q=http://127.0.0.1:30097

echo "=== 1) 组件状态 ==="
kubectl -n monitoring get deploy,pod | grep -E 'NAME|prometheus|minio|thanos'

echo
echo "=== 2) StoreAPI 邻居 ==="
curl -s "$Q/api/v1/stores" | python3 -c '
import sys,json
d=json.load(sys.stdin)["data"]
for k in ("sidecar","store"):
    for s in d.get(k,[]):
        print(k, s["name"], "lastError=", s["lastError"], "minTime=", s["minTime"], "maxTime=", s["maxTime"])
'

echo
echo "=== 3) 近实时 vs 历史 ==="
echo -n "now   count(up) = "; curl -s "$Q/api/v1/query?query=count(up)" | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(r[0]["value"][1] if r else "EMPTY")'
echo -n "11-29 06:00 sum(up) = "; curl -s "$Q/api/v1/query?query=sum(up)&time=1795960800" | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(r[0]["value"][1] if r else "EMPTY")'

echo
echo "=== 4) sidecar 上传计数 ==="
kubectl -n monitoring exec deploy/prometheus -c thanos-sidecar -- sh -c 'wget -qO- http://127.0.0.1:10902/metrics 2>/dev/null' \
  | grep -E 'thanos_shipper_(uploads|dir_sync)' | grep -v '^#'

echo
echo "=== 5) compactor 最近动作 ==="
kubectl -n monitoring logs deploy/thanos-compactor --since=30m 2>&1 | grep -E 'compaction available|compacted blocks|uploaded block|marking compacted' | tail -6

echo
echo "=== 6) 磁盘 ==="
df -h / | tail -1
du -sh /data/thanos/minio /data/thanos/store /data/thanos/compactor /data/monitoring/prometheus 2>/dev/null
