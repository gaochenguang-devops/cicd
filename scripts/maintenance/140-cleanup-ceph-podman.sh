#!/bin/bash
# 清理 cephadm/podman 残留：ceph 集群 + ceph 自带的 node-exporter
FSID=bf96fd96-c6d8-11f1-b4fd-000c2901e9ca
set -u

echo "############ [0] 先留证据：k8s node-exporter 为什么崩 ############"
kubectl -n monitoring logs node-exporter-hw46x --previous 2>&1 | tail -6
kubectl -n monitoring get pod node-exporter-hw46x -o jsonpath='{.status.containerStatuses[0].lastState.terminated.message}{"\n"}' 2>/dev/null
echo "--- 清理前磁盘 ---"
df -h / | tail -1

echo
echo "############ [1] 停 ceph 目标单元 ############"
systemctl stop "ceph-${FSID}.target" 2>&1
systemctl stop ceph.target 2>&1
systemctl disable "ceph-${FSID}.target" 2>&1
systemctl disable ceph.target 2>&1

echo
echo "############ [2] 删除 podman 里的 ceph 容器 ############"
for c in "ceph-${FSID}-mon-ceph-node-3" "ceph-${FSID}-crash-ceph-node-3" "ceph-${FSID}-node-exporter-ceph-node-3"; do
  if podman container exists "$c" 2>/dev/null; then
    podman rm -f "$c" >/dev/null 2>&1 && echo "removed: $c" || echo "FAILED: $c"
    sleep 1
  else
    echo "gone: $c"
  fi
done
# 兜底：按镜像名清掉任何漏网的 ceph
podman ps -a --format '{{.Names}} {{.Image}}' | grep -E 'ceph|node-exporter' | while read -r n i; do
  echo "extra kill: $n ($i)"; podman rm -f "$n" >/dev/null 2>&1
done

echo
echo "############ [3] 删除 systemd 单元文件 ############"
rm -rf "/etc/systemd/system/ceph-${FSID}.target.wants"
rm -f  "/etc/systemd/system/ceph-${FSID}@.service" \
       "/etc/systemd/system/ceph-${FSID}.target" \
       "/etc/systemd/system/ceph.target"
rm -rf "/etc/systemd/system/ceph.target.wants"
rm -f  "/etc/systemd/system/multi-user.target.wants/ceph-${FSID}.target" \
       "/etc/systemd/system/multi-user.target.wants/ceph.target"
rm -rf "/etc/systemd/system/system-ceph\\x2dbf96fd96\\x2dc6d8\\x2d11f1\\x2db4fd\\x2d000c2901e9ca.slice.d"
systemctl daemon-reload
systemctl reset-failed 2>/dev/null
echo "units left: $(ls /etc/systemd/system/ | grep -ci ceph)"

echo
echo "############ [4] 删除 ceph 状态目录与日志 ############"
du -sh /var/lib/ceph "/var/log/ceph/${FSID}" 2>/dev/null
rm -rf "/var/lib/ceph/${FSID}"
rm -rf "/var/log/ceph/${FSID}"
rm -rf /var/lib/cephadm 2>/dev/null
rm -rf /var/run/ceph/* 2>/dev/null
echo "var/lib/ceph: $(ls -A /var/lib/ceph 2>/dev/null | wc -l) 项"
echo "/etc/ceph: $(ls -A /etc/ceph 2>/dev/null | wc -l) 项"

echo
echo "############ [5] 清掉不再需要的镜像 ############"
podman rmi -f quay.io/ceph/ceph 2>&1 | tail -2
podman rmi -f quay.io/prometheus/node-exporter:v1.9.1 2>&1 | tail -2

echo
echo "############ [6] 让 k8s node-exporter 自己恢复 ############"
kubectl -n monitoring delete pod node-exporter-hw46x --ignore-not-found 2>&1
sleep 12
kubectl -n monitoring get pod -l app=node-exporter -o wide 2>&1
kubectl -n monitoring get endpoints node-exporter 2>&1

echo
echo "############ [7] 收尾核对 ############"
echo "--- podman 剩余容器 ---"
podman ps -a --format '{{.Names}}  {{.Image}}  {{.Status}}'
echo "--- ceph 相关进程 ---"
ps -ef | grep -i ceph | grep -v grep || echo "无 ceph 进程"
echo "--- 9100 监听 ---"
ss -lntp | grep 9100 || echo "9100 无监听"
echo "--- 失败单元 ---"
systemctl list-units --failed --no-pager --no-legend | head -10 || true
echo "--- 清理后磁盘 ---"
df -h / | tail -1