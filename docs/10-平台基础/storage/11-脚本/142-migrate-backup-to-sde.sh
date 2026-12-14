#!/bin/bash
# 迁移备份数据到 /backup（独立物理盘），并清理 ceph 遗留的 LVM 元数据
set -u

echo "############ [1] 清理 ceph 遗留的 LVM 元数据记录 ############"
ls /etc/lvm/backup/ | grep -c '^ceph-' | xargs echo "backup 目录 ceph 记录数:"
ls /etc/lvm/archive/ | grep -c '^ceph-' | xargs echo "archive 目录 ceph 记录数:"
mkdir -p /root/lvm-ceph-meta-$(date +%Y%m%d)
mv /etc/lvm/backup/ceph-* /root/lvm-ceph-meta-$(date +%Y%m%d)/ 2>/dev/null
mv /etc/lvm/archive/ceph-* /root/lvm-ceph-meta-$(date +%Y%m%d)/ 2>/dev/null
echo "--- 再跑一次 vgs，看警告是否消失 ---"
vgs 2>&1

echo
echo "############ [2] 把现有备份复制到 /backup ############"
df -h /backup | tail -1
du -sh /home/backup
time rsync -aHAX --numeric-ids --info=progress2 /home/backup/ /backup/ 2>&1 | tail -3

echo
echo "############ [3] 核对 ############"
echo "源:   $(find /home/backup -type f | wc -l) 个文件, $(du -sh /home/backup | cut -f1)"
echo "目标: $(find /backup -type f | wc -l) 个文件, $(du -sh /backup | cut -f1)"
diff <(cd /home/backup && find . -type f | sort) <(cd /backup && find . -type f | sort) >/dev/null && echo "文件清单一致 OK" || echo "!! 文件清单不一致"
df -h /backup /home | tail -3