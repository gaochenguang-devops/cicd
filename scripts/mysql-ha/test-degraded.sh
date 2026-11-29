#!/bin/bash
# 演练 2：副本故障 → 读入口回落主库；演练 3：etcd 成员停摆 → 多数派仍在
set -uo pipefail
NS=mysql-ha
NODEIP=192.168.200.12
source /data/mysql-ha/secret.env
RO() { kubectl -n $NS exec deployment/mysql-b -c mysql -- mysql -h$NODEIP -P30307 -uroot -p$ROOT_PASS -N -e "$1" 2>/dev/null; }

echo "== 演练2：删掉副本 mysql-a 的 Pod =="
# 当前 master 是 mysql-b，副本是 mysql-a
kubectl -n $NS delete pod -l app=mysql-a --grace-period=0 --force >/dev/null 2>&1
for i in $(seq 1 40); do
  sleep 1
  H=$(RO "SELECT @@hostname;")
  if [ -n "$H" ]; then echo "第 ${i}s：30307 回落可用，落到 $H"; break; fi
  [ $i -eq 40 ] && echo "!! 40s 内 30307 不可用"
done
IP=$(kubectl -n $NS get pod -l app=mysql-b -o jsonpath='{.items[0].status.podIP}')
echo "master /health/ro -> $(curl -s -m3 -o /dev/null -w '%{http_code}' http://$IP:8080/health/ro)（应为 200：无健康副本时主库承担读流量）"

echo "== 演练3：停掉 etcd-0（三成员剩两，quorum 仍在） =="
kubectl -n $NS delete pod -l member=etcd-0 --grace-period=0 --force >/dev/null 2>&1
sleep 12
kubectl -n $NS get pods -l app=etcd -o wide
POD=$(kubectl -n $NS get pod -l member=etcd-1 -o jsonpath='{.items[0].metadata.name}')
kubectl -n $NS exec $POD -- /usr/local/bin/etcdctl --endpoints=http://127.0.0.1:2379 endpoint health 2>&1 | tail -2
echo "写入入口是否仍可用：$(RO 'SELECT 1;' >/dev/null 2>&1 && echo yes || echo no)"
echo "== 等 etcd-0 自动拉起 =="
sleep 20
kubectl -n $NS get pods -l app=etcd -o wide
kubectl -n $NS exec $POD -- /usr/local/bin/etcdctl --endpoints=http://127.0.0.1:2379 member list -w table 2>&1 | tail -5
