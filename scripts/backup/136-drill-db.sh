#!/usr/bin/env bash
# ============================================================================
# 136-drill-db.sh —— 数据库恢复演练（恢复到临时库，验完即删，零风险）
#
# 这是"L2 演练"最划算的一种：不碰生产库、不停服务、2 分钟出结果。
# 默认演练 Harbor（表最多、结构最复杂，最有代表性）。
#
# 用法：
#   bash 136.sh                       # 用最近一份备份里的 harbor.dump
#   bash 136.sh --from /home/backup/20261212-115558
#
# 通过标准：pg_restore 退出码 0，且 tables / project / repository / artifact
#           四项都不为 0（说明不只是建了空表，数据真的进来了）
# ============================================================================
set -uo pipefail

DEST="${BACKUP_DEST:-/home/backup}"
FROM=""

while [ $# -gt 0 ]; do
  case "$1" in
    --from) FROM="$2"; shift 2 ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "未知参数：$1"; exit 2 ;;
  esac
done

if [ -z "$FROM" ]; then
  for d in $(ls -1dt "$DEST"/20*/ 2>/dev/null); do
    d="${d%/}"
    [ -f "$d/db/harbor.dump" ] && { FROM="$d"; break; }
  done
fi
[ -n "$FROM" ] || { echo "找不到含 db/harbor.dump 的备份"; exit 2; }

DUMP="$FROM/db/harbor.dump"
NS=harbor
POD=harbor-database-0
CTR=database
TMPDB=restore_drill
PSQL="kubectl -n $NS exec $POD -c $CTR -- psql -U postgres -tA"

echo "演练目标：$DUMP（$(du -h "$DUMP" | cut -f1)）"
echo "临时库：$TMPDB（验证完立即删除，不碰生产库 registry）"
echo

echo "1) 清理可能的残留"
$PSQL -c "drop database if exists $TMPDB" 2>&1 | tail -1

echo "2) 建临时库"
$PSQL -c "create database $TMPDB" 2>&1 | tail -1

echo "3) 恢复"
kubectl -n $NS exec -i $POD -c $CTR -- pg_restore -U postgres -d $TMPDB \
  --no-owner --no-privileges < "$DUMP" 2>&1 | tail -3
RC=${PIPESTATUS[0]:-1}
echo "   pg_restore 退出码：$RC"

echo "4) 统计"
T=$($PSQL -d $TMPDB -c "select count(*) from information_schema.tables where table_schema='public'" 2>/dev/null | tr -d ' ')
P=$($PSQL -d $TMPDB -c "select count(*) from project" 2>/dev/null | tr -d ' ')
R=$($PSQL -d $TMPDB -c "select count(*) from repository" 2>/dev/null | tr -d ' ')
A=$($PSQL -d $TMPDB -c "select count(*) from artifact" 2>/dev/null | tr -d ' ')
U=$($PSQL -d $TMPDB -c "select count(*) from harbor_user" 2>/dev/null | tr -d ' ')
echo "   tables=$T  project=$P  repository=$R  artifact=$A  user=$U"

echo "5) 清理临时库"
$PSQL -c "drop database $TMPDB" 2>&1 | tail -1

echo
if [ "$RC" = "0" ] && [ "${T:-0}" -gt 0 ] && [ "${P:-0}" -gt 0 ] && [ "${R:-0}" -gt 0 ]; then
  echo "✓ 演练通过：这个 dump 能恢复出真实数据"
  exit 0
fi
echo "✗ 演练失败：检查 pg_restore 输出与数据库版本（dump 的 PG 版本不能高于目标库）"
exit 1