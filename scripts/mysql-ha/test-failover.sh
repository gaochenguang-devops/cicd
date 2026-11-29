#!/bin/bash
# 演练 1：主库进程/容器崩溃（快路径）——测 RTO，并验证旧主回归自动降级
set -uo pipefail
NS=mysql-ha
NODEIP=192.168.200.12
# shellcheck disable=SC1090
source /data/mysql-ha/secret.env
Q() { kubectl -n $NS exec deployment/mysql-a -c mysql -- mysql -h$NODEIP -P30306 -uroot -p$ROOT_PASS -N -e "$1" 2>/dev/null; }

echo "== 准备演示表 =="
Q "CREATE DATABASE IF NOT EXISTS demo; CREATE TABLE IF NOT EXISTS demo.t(id INT AUTO_INCREMENT PRIMARY KEY, v VARCHAR(64));"

echo "== 当前主库 =="
LEADER=$(Q "SELECT @@hostname;")
echo "leader=$LEADER"
DEP=$(echo "$LEADER" | sed -E 's/(mysql-[ab]).*/\1/')
SURV=$([ "$DEP" = "mysql-a" ] && echo mysql-b || echo mysql-a)

T0=$(date +%s)
echo "== 杀掉 $DEP 的 mysqld（删 Pod，模拟容器崩溃） =="
kubectl -n $NS delete pod -l app=$DEP --grace-period=0 --force >/dev/null 2>&1

echo "== 轮询写入入口 30306 =="
RTO=""
for i in $(seq 1 60); do
  sleep 1
  H=$(Q "SELECT @@hostname;" 2>/dev/null)
  if [ -n "$H" ]; then
    RTO=$(( $(date +%s) - T0 ))
    echo "第 ${i}s 恢复：写入落到 $H （RTO=${RTO}s）"
    Q "INSERT INTO demo.t(v) VALUES('after-failover-${RTO}s'); SELECT COUNT(*) FROM demo.t;"
    break
  fi
done
[ -z "$RTO" ] && echo "!! 60s 内未恢复"

echo "== 新主角色 =="
kubectl -n $NS exec deployment/$SURV -c mysql -- mysql -h$NODEIP -P30306 -uroot -p$ROOT_PASS -N -e \
  "SELECT CONCAT('sid=',@@server_id,' ro=',@@read_only,' sro=',@@super_read_only);" 2>/dev/null

echo "== 旧主回归（新 Pod 起来后应自动成为只读副本） =="
sleep 25
kubectl -n $NS get pods -l 'app in (mysql-a,mysql-b)' -o wide
for d in mysql-a mysql-b; do
  echo ">> $d"
  kubectl -n $NS exec deployment/$d -c mysql -- mysql -h127.0.0.1 -uroot -p$ROOT_PASS -N -e \
    "SELECT CONCAT('sid=',@@server_id,' ro=',@@read_only);" 2>/dev/null
  kubectl -n $NS exec deployment/$d -c mysql -- mysql -h127.0.0.1 -uroot -p$ROOT_PASS -e "SHOW REPLICA STATUS\G" 2>/dev/null \
    | grep -E 'Source_Host|Replica_IO_Running:|Replica_SQL_Running:|Seconds_Behind' | head -4
done
