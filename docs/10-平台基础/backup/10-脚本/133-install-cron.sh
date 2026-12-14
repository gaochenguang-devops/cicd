#!/usr/bin/env bash
# ============================================================================
# 133-install-cron.sh —— 装定时任务（分层频率，适配单盘容量）
#
# 每日 02:30  etcd + k8s + db + config + gitlab   ≈ 110 MB / 40 s
# 每周日 03:00  fs 文件卷                          ≈ 1.9 GB / 40 s
# 每周日 03:30  registry 镜像层（硬链接增量）       ≈ 0.5 GB / 15 s
# 每周日 05:00  刷新 /home 应急副本（只留一份）
# 每月 1 日 04:00 校验并写报告
#
# 用法：bash 133-install-cron.sh [--dest /backup]
# 卸载：rm -f /etc/cron.d/platform-backup
# ============================================================================
set -uo pipefail

DEST="${BACKUP_DEST:-/backup}"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
RUN_DIR=/root/bk

while [ $# -gt 0 ]; do
  case "$1" in
    --dest) DEST="$2"; shift 2 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "未知参数：$1"; exit 2 ;;
  esac
done

mkdir -p "$RUN_DIR" "$DEST/logs"
for f in 130-backup.sh 131-restore.sh 132-verify.sh 134-offsite.sh 143-quick-copy.sh; do
  if [ -f "$SRC_DIR/$f" ]; then
    cp -f "$SRC_DIR/$f" "$RUN_DIR/${f%%-*}.sh"
    sed -i 's/\r$//' "$RUN_DIR/${f%%-*}.sh"
    chmod +x "$RUN_DIR/${f%%-*}.sh"
  fi
done
# 校验逻辑在 Python 里（bash 管道会挂死），两个文件要一起装
if [ -f "$SRC_DIR/132-verify.py" ]; then
  cp -f "$SRC_DIR/132-verify.py" "$RUN_DIR/132-verify.py"
  chmod +x "$RUN_DIR/132-verify.py"
fi

cat > /etc/cron.d/platform-backup <<EOF
# 平台分层备份（由 133-install-cron.sh 生成，改完记得看 /home/backup/logs）
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
BACKUP_DEST=$DEST

# 每日：元数据 + 数据库 + 配置（小、快、最重要）
30 2 * * * root /root/bk/130.sh --only etcd,k8s,db,config,gitlab >> $DEST/logs/cron.log 2>&1

# 每周：文件卷（Jenkins/Nexus/Sonar/Artifactory/ES/Loki/Thanos）
0 3 * * 0 root /root/bk/130.sh --only fs >> $DEST/logs/cron.log 2>&1

# 每周：Harbor 镜像层（硬链接增量，不重复占空间）
30 3 * * 0 root /root/bk/130.sh --only registry --with-registry --prune >> $DEST/logs/cron.log 2>&1

# 每周：刷新 /home 应急副本（/backup 盘万一挂了还能恢复）
0 5 * * 0 root /root/bk/143.sh >> $DEST/logs/quickcopy.log 2>&1

# 每月：校验最近一份并出报告
0 4 1 * * root /root/bk/132.sh --latest > $DEST/logs/verify-\$(date +\%Y\%m).log 2>&1
EOF
chmod 644 /etc/cron.d/platform-backup

cat > /etc/logrotate.d/platform-backup <<EOF
$DEST/logs/*.log {
    weekly
    rotate 8
    compress
    missingok
    notifempty
    copytruncate
}
EOF

echo "已安装："
echo "  /etc/cron.d/platform-backup"
echo "  /etc/logrotate.d/platform-backup"
echo "  脚本副本：$RUN_DIR/{130,131,132,134}.sh"
echo
echo "验证："
echo "  cat /etc/cron.d/platform-backup"
echo "  systemctl status crond --no-pager | head -3"
echo "  tail -f $DEST/logs/cron.log"
echo
echo "建议立刻手动跑一次，确认脚本在 cron 环境里也能跑通："
echo "  bash $RUN_DIR/130.sh --only etcd,k8s,db,config,gitlab"