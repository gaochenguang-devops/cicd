#!/bin/bash
# 双写检测：在一次切换期间高频采样 HAProxy rw 后端，统计"同时 UP"的数量。
# 任何时刻 >1 都意味着两个节点都自称可写 —— 即双主。
set -uo pipefail
NODEIP=192.168.200.12
DURATION=${1:-40}
INTERVAL=${2:-0.3}

up_count() {
  curl -s -m1 "http://$NODEIP:30404/stats;csv" \
    | awk -F, '$1=="bk_mysql_rw" && $2!="BACKEND" && $18=="UP" {c++} END {print c+0}'
}

echo "采样 ${DURATION}s，间隔 ${INTERVAL}s；期间触发一次切换"
MAX=0
BAD=0
i=0
END=$(( $(date +%s) + DURATION ))
while [ "$(date +%s)" -lt "$END" ]; do
  C=$(up_count)
  [ "$C" -gt "$MAX" ] && MAX=$C
  if [ "$C" -gt 1 ]; then
    BAD=$((BAD+1))
    echo "!! 检测到 $C 个可写后端 @ $(date +%T)"
  fi
  i=$((i+1))
  sleep "$INTERVAL"
done
echo "采样次数=$i 最大同时可写后端=$MAX 双写样本=$BAD"
[ "$MAX" -le 1 ] && echo "结论：未发现双主窗口" || echo "结论：存在双主风险"
