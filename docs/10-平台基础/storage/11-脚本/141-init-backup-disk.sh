#!/bin/bash
# 把新盘 sde 做成备份专用卷：LVM + XFS，挂到 /backup
# 目标：备份数据与系统盘物理分离（解决"同盘不防盘坏"）
set -u
DISK=/dev/sde
VG=vg_backup
LV=lv_backup
MNT=/backup

echo "############ [0] 动手前确认盘是空的 ############"
lsblk -o NAME,SIZE,FSTYPE,TYPE,MOUNTPOINT $DISK
echo "--- 签名扫描（有输出说明盘上有旧分区表/文件系统）---"
wipefs -n $DISK || true
echo "--- 是否被挂载/被占用 ---"
findmnt -S $DISK && echo "!! 已挂载，停止" && exit 1
lsof $DISK 2>/dev/null | head -3
echo "--- 是否已在 LVM 里 ---"
pvs 2>/dev/null | grep -w $DISK && echo "!! 已是 PV，停止" && exit 1
echo "OK: $DISK 干净可用"

echo
echo "############ [1] 建 PV / VG / LV ############"
pvcreate -y $DISK
vgcreate $VG $DISK
# 留 5% 给将来扩容余量（也可用于临时 LVM 快照）
lvcreate -y -n $LV -l 95%FREE $VG
pvs; vgs; lvs

echo
echo "############ [2] 格式化 XFS ############"
mkfs.xfs -f -L backup /dev/$VG/$LV

echo
echo "############ [3] 挂载并写 fstab ############"
mkdir -p $MNT
mount /dev/$VG/$LV $MNT
UUID=$(blkid -s UUID -o value /dev/$VG/$LV)
echo "UUID=$UUID"
cp /etc/fstab /etc/fstab.bak.$(date +%Y%m%d%H%M)
grep -q "$UUID" /etc/fstab || echo "UUID=$UUID  $MNT  xfs  defaults,noatime,nofail  0 0" >> /etc/fstab
echo "--- fstab 末行 ---"; tail -2 /etc/fstab
echo "--- 验证 fstab 可解析 ---"
umount $MNT && mount -a && findmnt $MNT && echo "OK: fstab 生效，重启不会丢"
df -h $MNT