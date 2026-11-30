#!/bin/bash
# 演练 5：主库"能连但写不了"（收回 haagent 在 ha_meta 的 INSERT 权限）
# 验证 P0-1：写探针连续失败 → 主动降级让位 → 对端接管；而不是攥着租约让写入口 503。
set -uo pipefail
NS=mysql-ha
NODEIP=192.168.200.12
# shellcheck disable=SC1090
source /data/mysql-ha/secret.env
q() { kubectl -n $NS exec deployment/$1 -c mysql -- mysql -h127.0.0.1 -uroot -p$ROOT_PASS -N -e "$2" 2>/dev/null; }
vip() { kubectl -n $NS exec deployment/mysql-a -c mysql -- mysql -h$NODEIP -P30306 -uroot -p$ROOT_PASS -N -e "$1" 2>/dev/null; }
podip() { kubectl -n $NS get pod -l app=$1 -o jsonpath='{.items[0].status.podIP}'; }

LEADER=$(vip "SELECT @@hostname;")
DEP=$(echo "$LEADER" | sed -E 's/(mysql-[ab]).*/\1/')
SURV=$([ "$DEP" = "mysql-a" ] && echo mysql-b || echo mysql-a)
IPL=$(podip "$DEP"); IPS=$(podip "$SURV")
echo "当前主库=$LEADER 挂载点=$IPL，对端=$SURV($IPS)"

echo "== 收回 $DEP 上 haagent 的写权限（写探针必然失败） =="
q "$DEP" "REVOKE INSERT ON ha_meta.* FROM 'haagent'@'%'; FLUSH PRIVILEGES;"

T0=$(date +%s)
echo "== 观察 leader 的 /health/rw 何时转 503，以及何时让位 =="
RW_DOWN=""
for i in $(seq 1 40); do
  sleep 1
  code=$(curl -s -o /dev/null -w '%{http_code}' -m 2 http://$IPL:8080/health/rw)
  if [ "$code" != "200" ] && [ -z "$RW_DOWN" ]; then
    RW_DOWN=$(( $(date +%s) - T0 ))
    echo "  ${RW_DOWN}s 时 leader /health/rw -> $code（写探针已被识别）"
  fi
  H=$(vip "SELECT @@hostname;" 2>/dev/null)
  if [ -n "$H" ] && [ "$H" != "$LEADER" ]; then
    echo "  第 ${i}s：写入口已由 $H 接管（距收回权限 $(( $(date +%s) - T0 ))s）"
    LEADER_NEW="$H"
    break
  fi
done

echo "== 恢复权限 =="
q "$DEP" "GRANT INSERT, UPDATE, DELETE, CREATE, DROP ON ha_meta.* TO 'haagent'@'%'; FLUSH PRIVILEGES;"

echo "== 让位原因与状态 =="
curl -s -m2 http://$IPL:8080/status | head -c 400; echo
curl -s -m2 http://$IPS:8080/status | head -c 400; echo

echo "== 等 20s 后确认复制链与双写风险 =="
sleep 20
for d in mysql-a mysql-b; do
  echo ">> $d"
  q "$d" "SELECT CONCAT('sid=',@@server_id,' ro=',@@read_only);"
  q "$d" "SHOW REPLICA STATUS\G" | grep -E 'Source_Host|Replica_IO_Running:|Replica_SQL_Running:|Last_Error' | head -5
done
echo "== 双写检查：两节点 ro 之和应为 1 =="
RO_SUM=$(q mysql-a "SELECT @@read_only;" | head -1)
RO_S2=$(q mysql-b "SELECT @@read_only;" | head -1)
echo "mysql-a ro=$RO_SUM  mysql-b ro=$RO_S2"
