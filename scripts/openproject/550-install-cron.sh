#!/bin/bash
# 550-install-cron.sh —— 把 LDAP -> OpenProject 组/角色同步装成每小时任务
# 幂等：重复执行只会替换同名的 cron 行。卸载：crontab -l | grep -v op-sync | crontab -
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCHEDULE="${SYNC_CRON:-17 * * * *}"
LINE="$SCHEDULE $DIR/sync-groups.sh >> /var/log/openproject-sync.log 2>&1"

command -v crontab >/dev/null || { echo "没有 crontab，请先 dnf install -y cronie && systemctl enable --now crond"; exit 1; }

touch /var/log/openproject-sync.log
( crontab -l 2>/dev/null | grep -v 'openproject/.*sync-groups.sh' || true; echo "$LINE" ) | crontab -
systemctl enable --now crond >/dev/null 2>&1 || true

echo "已安装：$LINE"
crontab -l | grep 'sync-groups.sh'
systemctl is-active crond
