#!/bin/bash
set -u
echo "=== 注册表连通性 ==="
for u in https://docker.elastic.co/v2/ https://registry-1.docker.io/v2/ https://docker.m.daocloud.io/v2/ https://harbor.corp.local/v2/; do
  code=$(curl -s -o /dev/null -m 8 -w '%{http_code}' -k "$u" 2>/dev/null)
  printf "%-42s %s\n" "$u" "$code"
done
echo ""
echo "=== podman 现有配置 ==="
podman info --format '{{.Registries}}' 2>/dev/null | head -20
cat /etc/containers/registries.conf 2>/dev/null | grep -vE '^\s*#|^\s*$' | head -30
echo ""
echo "=== Harbor 磁盘占用 ==="
df -h /data 2>/dev/null | tail -1
du -sh /data/registry 2>/dev/null | tail -1