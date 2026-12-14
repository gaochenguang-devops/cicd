#!/usr/bin/env bash
# ============================================================================
# 143-quick-copy.sh —— 刷新 /home 应急副本
#
# 定位：/backup 是独立盘 sde；/home 在系统盘 sda。把最新一份同步到 /home，
#       保证"备份盘挂了"时还有一份能立刻拿来恢复的（但它救不了整机丢失）。
#       只保留一份，每周覆盖，不累积。
#
# 用法：bash 143-quick-copy.sh [--src /backup] [--dst /home/backup]
# 退出码：0 成功；1 找不到可用备份
# ============================================================================
set -uo pipefail

SRC="${BACKUP_DEST:-/backup}"
DST="${QUICK_COPY_DST:-/home/backup}"

while [ $# -gt 0 ]; do
  case "$1" in
    --src) SRC="$2"; shift 2 ;;
    --dst) DST="$2"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "未知参数：$1"; exit 2 ;;
  esac
done

mkdir -p "$DST"
LATEST="$(find "$SRC" -maxdepth 1 -type d -name '20*' | sort | tail -1)"
if [ -z "$LATEST" ]; then
  echo "!! $SRC 下没有备份目录"; exit 1
fi
NAME="$(basename "$LATEST")"
echo "[$(date +%H:%M:%S)] 源：$LATEST"

# 先清掉旧的应急副本（只留一份，避免 sda 被撑满）
for d in "$DST"/20*; do
  [ -d "$d" ] || continue
  [ "$(basename "$d")" = "$NAME" ] && continue
  echo "  删除旧副本：$(basename "$d") ($(du -sh "$d" | cut -f1))"
  rm -rf "$d"
done

mkdir -p "$DST/$NAME"
time rsync -aHAX --numeric-ids --delete "$LATEST/" "$DST/$NAME/"

echo "--- 核对 ---"
echo "源:   $(find "$LATEST" -type f | wc -l) 个文件"
echo "副本: $(find "$DST/$NAME" -type f | wc -l) 个文件"
df -h / /home "$SRC" | tail -3