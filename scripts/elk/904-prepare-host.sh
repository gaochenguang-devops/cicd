#!/bin/bash
# ELK 前置：宿主机内核参数 + filebeat/busybox 镜像转存
set -u
REG=192.168.200.12:30090
LOG=/tmp/pull-elk2.log
: > $LOG

echo "=== 宿主内核参数 ===" | tee -a $LOG
cur=$(cat /proc/sys/vm/max_map_count)
echo "vm.max_map_count 当前=$cur" | tee -a $LOG
if [ "$cur" -lt 262144 ]; then
  sysctl -w vm.max_map_count=262144 | tee -a $LOG
  echo "vm.max_map_count=262144" > /etc/sysctl.d/99-elasticsearch.conf
  echo "已写入 /etc/sysctl.d/99-elasticsearch.conf（重启后仍生效）" | tee -a $LOG
else
  echo "已满足，无需修改" | tee -a $LOG
fi

podman login -u admin -p '__HARBOR_ADMIN_PASS__' $REG >>$LOG 2>&1

push_one() {
  src=$1; dst=$2
  if podman image exists "$dst"; then echo "exists $dst" | tee -a $LOG; return 0; fi
  podman pull "$src" >>$LOG 2>&1 || { echo "PULL_FAIL $src" | tee -a $LOG; return 1; }
  podman tag "$src" "$dst"
  podman push "$dst" >>$LOG 2>&1 || { echo "PUSH_FAIL $dst" | tee -a $LOG; return 1; }
  echo "pushed $dst" | tee -a $LOG
}

echo "=== busybox ===" | tee -a $LOG
push_one docker.io/library/busybox:1.36 $REG/library/busybox:1.36

echo "=== filebeat ===" | tee -a $LOG
push_one docker.io/elastic/filebeat:8.15.3 $REG/library/filebeat:8.15.3

echo "=== DONE ===" | tee -a $LOG