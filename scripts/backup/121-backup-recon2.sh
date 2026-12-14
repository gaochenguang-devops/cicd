#!/usr/bin/env bash
# 备份方案设计补充侦察（只读）
set -u
echo "########## A. GitLab 到底怎么跑的 ##########"
systemctl is-active gitlab-runsvdir 2>&1
systemctl list-units --type=service --no-pager 2>/dev/null | grep -iE "gitlab|gitaly|postgresql|redis" | head -10
echo "-- 进程 --"
ps -ef | grep -E "gitlab|gitaly|puma|sidekiq" | grep -v grep | head -6
echo "-- 目录 --"
ls -lh /var/opt/gitlab 2>/dev/null | head -8
ls -lh /etc/gitlab 2>/dev/null | head -5
echo "-- 容器运行时里的 gitlab --"
crictl ps 2>/dev/null | grep -i gitlab | head -5 || echo "crictl 无 gitlab"
podman ps 2>/dev/null | grep -i gitlab | head -3 || true
echo "-- 端口 --"
ss -lntp 2>/dev/null | grep -E ":80 |:443 |:8080 |:22 " | head -8
echo
echo "########## B. /data 各目录大小 ##########"
du -sh /data/* 2>/dev/null | sort -h
echo
echo "########## C. 各数据库 Pod 与版本 ##########"
for ns in harbor keycloak openproject sonar artifactory; do
  echo "--- $ns ---"
  kubectl -n $ns get pod --no-headers 2>/dev/null | grep -iE "database|postgres|-pg|redis|valkey" | awk '{print "  ",$1,$3}'
done
echo "-- harbor database 版本 --"
kubectl -n harbor exec harbor-database-0 -- psql --version 2>&1 | head -2
echo "-- keycloak pg 版本 --"
kubectl -n keycloak get pod --no-headers 2>/dev/null | grep -i postgres | awk '{print $1}' | head -1
echo
echo "########## D. MinIO 存储方式（是否持久） ##########"
kubectl -n monitoring get deploy minio -o jsonpath='{.spec.template.spec.volumes}' 2>&1; echo
kubectl -n monitoring get pod -l app=minio -o jsonpath='{.items[0].spec.containers[0].args}' 2>&1 | head -c 400; echo
echo
echo "########## E. ES 插件与容量 ##########"
curl -s -m 5 http://127.0.0.1:30200/_cat/plugins 2>/dev/null | head -5 || echo "无插件或不可达"
echo "-- 索引总量 --"
curl -s -m 8 "http://127.0.0.1:30200/_cat/indices?h=index,store.size&bytes=b" 2>/dev/null | awk '{s+=$2; n++} END{printf "索引 %d 个，共 %.2f MB\n", n, s/1024/1024}'
echo "-- 业务索引 TOP5 --"
curl -s -m 8 "http://127.0.0.1:30200/_cat/indices?h=index,store.size&s=store.size:desc" 2>/dev/null | head -5
echo
echo "########## F. Longhorn 设置与卷副本 ##########"
kubectl -n longhorn-system get settings 2>&1 | grep -iE "backup|snapshot|replica" | head -8
kubectl -n longhorn-system get replicas.longhorn.io 2>&1 | head -6
kubectl -n longhorn-system get nodes.longhorn.io 2>&1 | head -4
echo
echo "########## G. 备份工具可用性 ##########"
for c in restic rclone velero etcdctl pg_dump mysqldump tar zstd pigz openssl; do
  printf "  %-10s " "$c"; command -v $c >/dev/null && echo "OK $($c --version 2>&1 | head -1 | cut -c1-40)" || echo "缺失"
done
echo
echo "########## H. 关键数据库连接参数（从 Secret 取名，不打印口令） ##########"
kubectl -n keycloak get secret 2>/dev/null | grep -iE "pg|postgres|db" | head -3
kubectl -n openproject get secret 2>/dev/null | grep -iE "pg|postgres|db" | head -3
kubectl -n sonar get secret 2>/dev/null | grep -iE "pg|postgres|db" | head -3
kubectl -n artifactory get secret 2>/dev/null | grep -iE "pg|postgres|db" | head -3
echo
echo "########## I. 容量测算依据 ##########"
kubectl get pvc -A --no-headers 2>/dev/null | awk '{print $5}' | sed 's/Gi//' | awk '{s+=$1} END{print "PVC 申请总量: "s" Gi"}'
du -sh /data 2>/dev/null
echo "-- home 可用 --"
df -h /home | tail -1
echo
echo "########## J. 现有清单仓库规模（配置备份体积） ##########"
cd /root/cicd 2>/dev/null && { du -sh . ; git rev-parse --short HEAD 2>/dev/null; } || echo "服务器无 /root/cicd"
echo
echo "########## K. 时间与 NTP（备份命名依赖） ##########"
date; timedatectl 2>/dev/null | head -4