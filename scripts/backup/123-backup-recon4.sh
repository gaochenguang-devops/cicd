#!/usr/bin/env bash
set -u
echo "########## A. 各组件的 PG Pod 精确名字 ##########"
for ns in keycloak openproject sonar artifactory harbor; do
  echo "--- $ns ---"
  kubectl -n $ns get pod -o custom-columns='NAME:.metadata.name,IMAGE:.spec.containers[0].image' --no-headers 2>/dev/null
done
echo
echo "########## B. DB Secret 的 key 列表（不打印值） ##########"
for pair in "keycloak:keycloak-db" "sonar:sonar-db" "artifactory:artifactory-db" "harbor:harbor-database" "openproject:openproject-db"; do
  ns=${pair%%:*}; sec=${pair##*:}
  echo -n "$ns/$sec: "
  kubectl -n $ns get secret $sec -o json 2>/dev/null | python3 -c "
import json,sys
try:
    d=json.load(sys.stdin); print(','.join(d.get('data',{}).keys()))
except Exception: print('不存在')
"
done
echo "-- openproject 的 secret 名 --"
kubectl -n openproject get secret --no-headers 2>/dev/null | awk '{print $1}'
echo
echo "########## C. etcdctl 直接 exec（不经过 sh） ##########"
kubectl -n kube-system exec etcd-pxe-boot-test-1 -c etcd -- etcdctl version 2>&1 | head -4
echo "-- 试快照写到 hostPath --"
kubectl -n kube-system exec etcd-pxe-boot-test-1 -c etcd -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /var/lib/etcd/_probe.db 2>&1 | tail -4
ls -lh /var/lib/etcd/_probe.db 2>/dev/null && rm -f /var/lib/etcd/_probe.db && echo "宿主机可见 ✅ 已删除探针"
echo
echo "########## D. 服务器上项目目录在哪 ##########"
ls -d /root/cicd /opt/cicd /data/manifests /data/gitops 2>/dev/null
ls /root | head -12
echo
echo "########## E. GitLab 备份命令可用性 ##########"
gitlab-backup --help 2>&1 | head -6
ls -l /var/opt/gitlab/backups
echo
echo "########## F. 各 PG 容器内 pg_dump 版本 ##########"
for p in keycloak/keycloak-postgresql-0 openproject/openproject-postgresql-0 sonar/sonar-postgresql-0 artifactory/artifactory-postgresql-0; do
  echo -n "$p: "; kubectl -n ${p%%/*} exec ${p##*/} -- pg_dump --version 2>&1 | head -1
done