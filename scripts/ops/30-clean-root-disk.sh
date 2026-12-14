#!/usr/bin/env bash
# 清理节点根盘（/ 已 90%）。只删「可再生成 / 明确过期」的东西，不碰 Longhorn、Harbor registry blobs、etcd、GitLab 数据。
set -uo pipefail

before=$(df --output=avail -m / | tail -1)
echo "清理前可用: ${before} MB"
echo

echo "== ① podman 未使用的镜像/容器（保留正在跑的 openldap / phpldapadmin）"
podman system prune -af 2>&1 | tail -3
echo "   现在:"; podman system df 2>/dev/null | tail -4

echo
echo "== ② Harbor Trivy 库的过期备份（2026-12-08 的 .bak，当前库仍在）"
for d in /data/harbor/trivy/trivy/db.bak-* /data/harbor/trivy/trivy/java-db.bak-*; do
  [ -d "$d" ] || continue
  sz=$(du -sh "$d" | cut -f1)
  rm -rf "$d" && echo "   删除 $d ($sz)"
done

echo
echo "== ③ libguestfs 残留 appliance"
for d in /var/tmp/.guestfs-*; do
  [ -d "$d" ] || continue
  sz=$(du -sh "$d" | cut -f1)
  rm -rf "$d" && echo "   删除 $d ($sz)"
done

echo
echo "== ④ 轮转过的日志（保留当前正在写的那个文件）"
find /var/log/gitlab -type f \( -name '*.log.[0-9]*' -o -name '*.gz' \) -print -delete 2>/dev/null | wc -l | xargs echo "   删除 gitlab 轮转文件数:"
find /var/log/pods -type f \( -name '*.log.[0-9]*' -o -name '*.gz' \) -print -delete 2>/dev/null | wc -l | xargs echo "   删除 pod 轮转文件数:"
find /var/log -maxdepth 1 -type f -name '*.gz' -delete 2>/dev/null
find /var/log/audit -type f -name 'audit.log.[0-9]*' -delete 2>/dev/null
echo "   /var/log 现在: $(du -sh /var/log | cut -f1)"

echo
echo "== ⑤ journal 收敛到 200M"
journalctl --vacuum-size=200M 2>&1 | tail -2

echo
echo "== ⑥ containerd 中未被任何容器使用的镜像"
crictl rmi --prune 2>&1 | tail -3

echo
after=$(df --output=avail -m / | tail -1)
echo "清理后可用: ${after} MB （释放 $(( (after-before)/1024 )) GB）"
df -h /