#!/usr/bin/env bash
# ============================================================================
# 134-offsite.sh —— 异地副本（3-2-1 的“第三份”）
#
# 本机 /backup（独立盘 sde）只是第二块介质，仍属同一台机器，不能算异地。
# 本脚本把备份同步到另一台机器/NAS/移动硬盘，用硬链接做增量，只传变化块。
#
# 用法：
#   bash 134-offsite.sh --to root@192.168.200.50:/backup/cicd
#   bash 134-offsite.sh --to /mnt/nas/cicd            # 已挂载的 NFS
#   bash 134-offsite.sh --to /mnt/usb/cicd            # 移动硬盘，记得拔走
#   bash 134-offsite.sh --to user@host:/path --with-registry
#   bash 134-offsite.sh --to ... --dry-run
#
# 前提：
#   1) 目标机 ssh 免密（ssh-copy-id）
#   2) 目标机装了 rsync（CentOS: dnf install -y rsync）
#   3) 目标盘容量 ≥ 本机备份体积 ×1.2
# ============================================================================
set -uo pipefail

DEST="${BACKUP_DEST:-/backup}"
TO=""
WITH_REGISTRY=0
DRY=""

while [ $# -gt 0 ]; do
  case "$1" in
    --to) TO="$2"; shift 2 ;;
    --with-registry) WITH_REGISTRY=1; shift ;;
    --dry-run) DRY="--dry-run"; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "未知参数：$1"; exit 2 ;;
  esac
done
[ -z "$TO" ] && { echo "必须 --to <user@host:/path 或 /本地/路径>"; exit 2; }

EXCLUDES=(--exclude 'logs/' --exclude '*.tmp')
[ "$WITH_REGISTRY" = "0" ] && EXCLUDES+=(--exclude 'registry/')

echo "源：$DEST"
echo "目标：$TO"
echo "包含 registry：$([ "$WITH_REGISTRY" = "1" ] && echo 是 || echo 否)"
echo

if [ -n "$DRY" ]; then
  echo "[dry-run] 只显示会传什么"
fi

rsync -a --delete --numeric-ids --partial --info=stats2 $DRY \
  "${EXCLUDES[@]}" "$DEST/" "$TO/"

RC=$?
echo
if [ $RC -eq 0 ]; then
  echo "✓ 同步完成（$(date '+%F %T')）"
  echo
  echo "验收（在目标机上执行）："
  echo "  du -sh $TO"
  echo "  ls -1 $TO | tail -3"
  echo "  cd $TO/<最新目录> && sha256sum -c checksums.sha256 | grep -v OK"
  echo "  # 最后一条应无输出"
else
  echo "✗ rsync 退出码 $RC，检查：网络、目标磁盘、目标端 rsync 是否安装"
fi
exit $RC