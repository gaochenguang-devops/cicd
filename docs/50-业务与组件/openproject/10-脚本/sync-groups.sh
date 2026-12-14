#!/bin/bash
# sync-groups.sh —— LDAP -> OpenProject 账号组 + 项目角色，一次性跑完
# 由 cron 调用（见 550-install-cron.sh），也可手工执行。
set -euo pipefail

ENV_FILE="${ENV_FILE:-/root/.op-sync.env}"
if [ -f "$ENV_FILE" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
fi

: "${OPENPROJECT_TOKEN:?OPENPROJECT_TOKEN 未设置（见 $ENV_FILE）}"
: "${LDAP_BIND_PASS:?LDAP_BIND_PASS 未设置（见 $ENV_FILE）}"

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
echo "[$(date '+%F %T')] ==== 同步开始"

python3 "$DIR/530-ldap-group-sync.py"
python3 "$DIR/540-map-groups-to-roles.py"

echo "[$(date '+%F %T')] ==== 同步结束"
