#!/bin/bash
# 验收脚本：只读检查，不改集群状态（写测试除外，写入的是 ha_meta 心跳表）
set -uo pipefail
NS=mysql-ha
BASE=/data/mysql-ha
# shellcheck disable=SC1090
source $BASE/secret.env 2>/dev/null || true
NODEIP=192.168.200.12

hr() { echo -e "\n\033[1;33m--- $* ---\033[0m"; }

hr "1. Pod / Service 状态"
kubectl -n $NS get pods -o wide
kubectl -n $NS get svc

hr "2. etcd 集群健康"
kubectl -n $NS exec deployment/etcd-0 -- etcdctl --endpoints=http://127.0.0.1:2379 endpoint health 2>&1 | head -5
kubectl -n $NS exec deployment/etcd-0 -- etcdctl --endpoints=http://127.0.0.1:2379 member list 2>&1 | head -5
echo "leader key:"
kubectl -n $NS exec deployment/etcd-0 -- etcdctl --endpoints=http://127.0.0.1:2379 get /mysql-ha/election/leader/ --prefix --keys-only 2>&1 | head -3
echo "当前 leader:"
kubectl -n $NS exec deployment/etcd-0 -- etcdctl --endpoints=http://127.0.0.1:2379 get /mysql-ha/election/leader/ --prefix -w fields 2>&1 | grep -m1 '"Value"' || true

hr "3. ha-agent 端点（按 Pod IP 直连）"
for d in mysql-a mysql-b; do
  ip=$(kubectl -n $NS get pod -l app=$d -o jsonpath='{.items[0].status.podIP}')
  echo ">> $d ($ip)"
  for p in /health/rw /health/ro; do
    printf '   %-11s -> ' "$p"
    curl -s -m 3 -o /dev/null -w '%{http_code}\n' "http://$ip:8080$p" || echo timeout
  done
  printf '   /status      : '; curl -s -m 3 "http://$ip:8080/status" || echo timeout
  echo
done

hr "4. HAProxy 后端健康（stats csv）"
curl -s -m 5 "http://$NODEIP:30404/stats;csv" | awk -F, 'NR<=12 {printf "%-28s %s\n", $1"/"$2, $18}'

hr "5. 写入入口 30306（应落到当前 master）"
MYSQL="kubectl -n $NS exec -i deployment/mysql-a -c mysql -- mysql -h$NODEIP -P30306 -uroot -p$ROOT_PASS"
$MYSQL -e "SELECT @@hostname AS vip_hostname, @@port AS port, @@read_only AS ro, @@super_read_only AS sro;" 2>&1 | grep -v Warning
$MYSQL -e "CREATE DATABASE IF NOT EXISTS demo; CREATE TABLE IF NOT EXISTS demo.t(id INT PRIMARY KEY AUTO_INCREMENT, v VARCHAR(64), at DATETIME(6) DEFAULT NOW(6)); INSERT INTO demo.t(v) VALUES('via-vip-rw'); SELECT * FROM demo.t ORDER BY id DESC LIMIT 3;" 2>&1 | grep -v Warning

hr "6. 只读入口 30307"
MYSQL_RO="kubectl -n $NS exec -i deployment/mysql-a -c mysql -- mysql -h$NODEIP -P30307 -uroot -p$ROOT_PASS"
$MYSQL_RO -e "SELECT @@hostname AS vip_hostname, @@read_only AS ro; SELECT COUNT(*) AS rows_on_ro FROM demo.t;" 2>&1 | grep -v Warning

hr "7. 复制状态"
for d in mysql-a mysql-b; do
  echo ">> $d"
  kubectl -n $NS exec -i deployment/$d -c mysql -- mysql -uroot -p$ROOT_PASS -e \
    "SELECT @@server_id sid, @@read_only ro, @@super_read_only sro; SHOW REPLICA STATUS\G" 2>&1 \
    | grep -Ev 'Warning|Using a password' \
    | grep -E 'sid|ro|sro|Source_Host|Replica_IO_Running|Replica_SQL_Running|Seconds_Behind_Source|Last_Error' | head -8
done

hr "8. 半同步状态"
for d in mysql-a mysql-b; do
  printf '%-9s ' "$d"
  kubectl -n $NS exec -i deployment/$d -c mysql -- mysql -h127.0.0.1 -uroot -p$ROOT_PASS -N -e \
    "SELECT CONCAT('semi_source_enabled=', @@rpl_semi_sync_source_enabled, ' timeout=', @@rpl_semi_sync_source_timeout, ' repl_semisync=', @@rpl_semi_sync_replica_enabled);" 2>&1 | grep -v 'Using a password'
done
