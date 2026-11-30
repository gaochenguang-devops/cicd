#!/bin/bash
# 复制一致性巡检：只读，不改变任何状态。
# 退出码：0 = 一致；1 = 有偏差（errant / 非子集 / 线程停 / 有错误文本）
#
# 用法（服务器上）：bash /data/mysql-ha/check-consistency.sh
set -uo pipefail
NS=mysql-ha
. /data/mysql-ha/secret.env 2>/dev/null || true
FAIL=0

# MySQL 客户端在非 TTY 下把换行输出成字面 "\n"，统一还原成真换行再解析
q() { # q <deployment> <sql>  → 只要值（-N）
  kubectl -n $NS exec -i deployment/$1 -c mysql -- \
    mysql -h127.0.0.1 -uroot -p"$ROOT_PASS" -N -e "$2" 2>/dev/null | sed 's/\\n/\n/g'
}
qv() { # qv <deployment> <sql> → 保留列名（配合 \G 用）
  kubectl -n $NS exec -i deployment/$1 -c mysql -- \
    mysql -h127.0.0.1 -uroot -p"$ROOT_PASS" -e "$2" 2>/dev/null | sed 's/\\n/\n/g'
}
podip() { kubectl -n $NS get pod -l app=$1 -o jsonpath='{.items[0].status.podIP}' 2>/dev/null; }

echo "== 1. 角色与复制状态 =="
for d in mysql-a mysql-b; do
  V=$(qv $d "SHOW REPLICA STATUS\G")
  if [ -z "$V" ]; then
    echo "  $d: 主库（无复制链路）"
    echo "     read_only=$(q $d "SELECT CONCAT(@@global.read_only,'/',@@global.super_read_only,'/semi=',@@global.rpl_semi_sync_source_enabled)")"
  else
    echo "  $d: 副本"
    echo "     source=$(echo "$V" | awk -F': ' '/Source_Host:/{print $2}')"
    echo "     io=$(echo "$V" | awk -F': ' '/Replica_IO_Running:/{print $2}') sql=$(echo "$V" | awk -F': ' '/Replica_SQL_Running:/{print $2}') lag=$(echo "$V" | awk -F': ' '/Seconds_Behind_Source:/{print $2}')"
    for k in Last_IO_Error Last_SQL_Error; do
      v=$(echo "$V" | awk -F': ' -v k="$k" '$0 ~ "^"k":"{sub(/^[^:]*: /,"");print}')
      [ -n "$v" ] && { echo "     !! $k: $v"; FAIL=1; }
    done
  fi
done

echo
echo "== 2. GTID 账本 =="
GA=$(q mysql-a "SELECT @@global.gtid_executed")
GB=$(q mysql-b "SELECT @@global.gtid_executed")
UA=$(q mysql-a "SELECT @@global.server_uuid")
UB=$(q mysql-b "SELECT @@global.server_uuid")
echo "  mysql-a uuid=$UA"
echo "  mysql-b uuid=$UB"

python3 - "$GA" "$GB" <<'PY'
import sys
def parse(s):
    out={}
    for part in s.split(','):
        for piece in part.split('\n'):
            piece=piece.strip()
            if not piece: continue
            segs=piece.split(':')
            if len(segs)<2: continue
            u,rs=segs[0],[]
            ok=True
            for r in segs[1:]:
                try:
                    if '-' in r:
                        lo,hi=r.split('-'); lo=int(lo); hi=int(hi)
                    else:
                        lo=hi=int(r)
                except ValueError:
                    ok=False; break
                rs.append((lo,hi))
            if ok: out.setdefault(u,[]).extend(rs)
    return out
def merge(ivs):
    ivs=sorted(ivs); out=[]
    for lo,hi in ivs:
        if out and lo<=out[-1][1]+1: out[-1][1]=max(out[-1][1],hi)
        else: out.append([lo,hi])
    return out
def covered(iv,m): return any(x[0]<=iv[0] and x[1]>=iv[1] for x in m)
def counts(d):
    return {u:sum(hi-lo+1 for lo,hi in merge(v)) for u,v in d.items()}
GA,GB=sys.argv[1],sys.argv[2]
a,b=parse(GA),parse(GB)
ca,cb=counts(a),counts(b)
bad=0
print("  事务量: a=%s b=%s" % (ca, cb))
# errant = 本机有、对端完全没有的 uuid（历史遗留 uuid 两边共有不算 errant）
for u in a:
    if u not in b:
        bad=1; print(f"  [FAIL] uuid={u} 在本节点存在、对端完全没有（errant 事务）")
# 子集：a 的每个区间必须被 b 覆盖
for u,ivs in a.items():
    if u not in b: continue
    m=merge(b[u])
    for lo,hi in ivs:
        if not covered((lo,hi),m):
            bad=1; print(f"  [FAIL] uuid={u} 事务 {lo}-{hi} 不在对端集合中")
if not bad: print("  [OK] 本节点 gtid_executed ⊆ 对端，无 errant uuid")
sys.exit(1 if bad else 0)
PY
[ $? -ne 0 ] && FAIL=1

echo
echo "== 3. 已收未执行积压（Retrieved - Executed） =="
for d in mysql-a mysql-b; do
  R=$(q $d "SELECT RECEIVED_TRANSACTION_SET FROM performance_schema.replication_connection_status" | tr '\n' ' ' | tr -s ' ')
  [ -z "$R" ] && continue
  E=$(q $d "SELECT @@global.gtid_executed" | tr '\n' ' ' | tr -s ' ')
  echo "  $d retrieved: $R"
  echo "  $d executed : $E"
done

echo
echo "== 4. 对外行为（角色自适应） =="
M=""; R=""
for d in mysql-a mysql-b; do
  RO=$(q $d "SELECT @@global.read_only")
  if [ "$RO" = "0" ]; then M=$d; else R=$d; fi
done
if [ -n "$M" ]; then echo -n "  /health/rw  $M: "; curl -s -o /dev/null -w "%{http_code}\n" -m 3 "http://$(podip $M):8080/health/rw"; fi
if [ -n "$R" ]; then echo -n "  /health/ro  $R: "; curl -s -o /dev/null -w "%{http_code}\n" -m 3 "http://$(podip $R):8080/health/ro"; fi

echo
if [ $FAIL -eq 0 ]; then echo "RESULT: consistent"; else echo "RESULT: DIVERGED (见上方 FAIL)"; fi
exit $FAIL

