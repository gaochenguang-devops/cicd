#!/bin/bash
# 拉 ELK 镜像 → 打 tag → 推 Harbor
set -u
REG=192.168.200.12:30090
V=8.15.3
LOG=/tmp/pull-elk.log
: > $LOG

echo "admin" > /dev/null
podman login -u admin -p '__HARBOR_ADMIN_PASS__' $REG >>$LOG 2>&1 || { echo "LOGIN_FAIL"; exit 1; }

for i in elasticsearch kibana logstash; do
  src="docker.io/library/$i:$V"
  dst="$REG/library/$i:$V"
  echo "=== $src ===" | tee -a $LOG
  if podman image exists "$dst"; then
    echo "already in local: $dst" | tee -a $LOG
  else
    podman pull "$src" >>$LOG 2>&1 || { echo "PULL_FAIL $src" | tee -a $LOG; continue; }
    podman tag "$src" "$dst" >>$LOG 2>&1
    podman push "$dst" >>$LOG 2>&1 || { echo "PUSH_FAIL $dst" | tee -a $LOG; continue; }
    echo "pushed $dst ($(podman image inspect --format '{{.Size}}' "$dst" 2>/dev/null | awk '{printf "%.0f MB", $1/1024/1024}'))" | tee -a $LOG
  fi
done
echo "=== DONE ===" | tee -a $LOG
tail -20 $LOG