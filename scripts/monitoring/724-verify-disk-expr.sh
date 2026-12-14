#!/usr/bin/env bash
set -uo pipefail
CL="corp-single-node"
ND=".*"
if ! curl -s -m 2 http://127.0.0.1:8001/version >/dev/null 2>&1; then
  nohup kubectl proxy --port=8001 >/tmp/kp.log 2>&1 &
  sleep 4
fi
q1=$(cat <<'E'
100 * (1 - (node_filesystem_avail_bytes{cluster=~"${CL}",fstype=~"ext4|xfs",mountpoint!~"/run/.*|/var/lib/kubelet/.*"}
  / node_filesystem_size_bytes{cluster=~"${CL}",fstype=~"ext4|xfs",mountpoint!~"/run/.*|/var/lib/kubelet/.*"}))
* on(instance) group_left(nodename) node_uname_info{nodename=~"${ND}"}
E
)
q1=${q1//\$\{CL\}/$CL}; q1=${q1//\$\{ND\}/$ND}

q2=$(cat <<'E'
100 * (1 - (node_filesystem_files_free{cluster=~"${CL}",fstype=~"ext4|xfs",mountpoint!~"/run/.*|/var/lib/kubelet/.*"}
  / node_filesystem_files{cluster=~"${CL}",fstype=~"ext4|xfs",mountpoint!~"/run/.*|/var/lib/kubelet/.*"}))
* on(instance) group_left(nodename) node_uname_info{nodename=~"${ND}"}
E
)
q2=${q2//\$\{CL\}/$CL}; q2=${q2//\$\{ND\}/$ND}

for name in 磁盘 inode; do
  if [ "$name" = "磁盘" ]; then Q="$q1"; else Q="$q2"; fi
  echo "=== $name 使用率（经 apiserver 代理直接问 Prometheus）==="
  curl -sG "http://127.0.0.1:8001/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/query" \
    --data-urlencode "query=$Q" | python3 -c '
import sys,json
r=json.load(sys.stdin)
if r.get("status")!="success":
    print("  ❌",r.get("errorType"),r.get("error")); raise SystemExit
res=r["data"]["result"]
print("  返回序列数:",len(res))
for s in res[:6]:
    print("   %-22s %-18s %6.2f%%"%(s["metric"].get("nodename","-"),s["metric"].get("mountpoint","-"),float(s["value"][1])))
'
done