#!/usr/bin/env bash
# 第三轮：确定每个有状态组件的"数据在哪、怎么导出"
set -u
echo "########## A. 已有 /data/backups 内容 ##########"
du -sh /data/backups 2>/dev/null
find /data/backups -maxdepth 2 -type d 2>/dev/null | head -20
find /data/backups -maxdepth 3 -type f 2>/dev/null | head -20
echo
echo "########## B. 所有 postgres 类 Pod（全命名空间） ##########"
kubectl get pod -A --no-headers 2>/dev/null | grep -iE "postgres|postgre|-pg-|database|mysql|mariadb|redis|valkey" | awk '{print $1"/"$2, $4}'
echo
echo "########## C. MySQL 到底在哪 ##########"
echo "-- /data/mysql-ha --"
ls /data/mysql-ha 2>/dev/null | head -10
echo "-- 进程 --"
ps -ef | grep -E "mysqld|mariadbd" | grep -v grep | head -3
echo "-- 端口 --"
ss -lntp 2>/dev/null | grep -E ":3306" | head -3
echo "-- k8s 里 --"
kubectl get svc -A 2>/dev/null | grep -iE "mysql|mariadb" | head -5
echo
echo "########## D. etcd Pod 与快照可行性 ##########"
kubectl -n kube-system get pod --no-headers 2>/dev/null | grep -i etcd
ETCD_POD=$(kubectl -n kube-system get pod --no-headers 2>/dev/null | grep -i etcd | awk '{print $1}' | head -1)
echo "POD=$ETCD_POD"
kubectl -n kube-system get pod $ETCD_POD -o jsonpath='{.spec.volumes}' 2>/dev/null | head -c 600; echo
echo "-- 容器内是否有 etcdctl --"
kubectl -n kube-system exec $ETCD_POD -- sh -c 'command -v etcdctl; etcdctl version 2>/dev/null | head -2' 2>&1 | head -5
echo
echo "########## E. GitLab 数据实际体积 ##########"
du -sh /var/opt/gitlab/git-data /var/opt/gitlab/gitlab-rails /var/opt/gitlab/postgresql /var/opt/gitlab/redis 2>/dev/null
echo "-- 版本 --"
cat /opt/gitlab/version-manifest.txt 2>/dev/null | head -2
echo "-- 是否外部 PG --"
grep -E "postgresql\['enable'\]|gitlab_rails\['db_" /etc/gitlab/gitlab.rb 2>/dev/null
echo
echo "########## F. Harbor registry 体积与构成 ##########"
du -sh /data/harbor/* 2>/dev/null
echo "-- 项目/仓库数量 --"
docker_bin=$(command -v docker || echo "")
"$docker_bin" images 2>/dev/null | head -3
curl -sk -u "admin:${HARBOR_ADMIN_PASS:-__HARBOR_ADMIN_PASS__}" https://127.0.0.1:30090/api/v2.0/projects?page_size=100 2>/dev/null | python3 -c "
import json,sys
try:
    d=json.load(sys.stdin); print('项目数:',len(d)); [print(' ',p['name'],'public=',p.get('metadata',{}).get('public')) for p in d]
except Exception as e: print('API 取不到:',e)
" 2>/dev/null
echo
echo "########## G. ES 索引保留策略 ##########"
curl -s -m 5 "http://127.0.0.1:30200/_ilm/policy" 2>/dev/null | head -c 400; echo
curl -s -m 5 "http://127.0.0.1:30200/k8s-logs-2026.12.12/_settings?pretty" 2>/dev/null | grep -E "lifecycle|number_of_replicas|number_of_shards" | head -5
echo "-- 磁盘水位 --"
curl -s -m 5 "http://127.0.0.1:30200/_cat/allocation?v" 2>/dev/null
echo
echo "########## H. thanos/minio 体积 ##########"
du -sh /data/thanos/* 2>/dev/null | head
echo
echo "########## I. 各组件镜像版本（恢复时对齐） ##########"
kubectl get deploy -A -o json 2>/dev/null | python3 -c "
import json,sys
d=json.load(sys.stdin)
seen=set()
for x in d['items']:
    ns=x['metadata']['namespace']
    for c in x['spec']['template']['spec']['containers']:
        k=(ns,c['image'])
        if ns in ('kube-system','longhorn-system','cattle-system','fleet-system','cattle-fleet-system'): continue
        if k in seen: continue
        seen.add(k)
        print('%-14s %s'%(ns,c['image']))
" | sort | head -45