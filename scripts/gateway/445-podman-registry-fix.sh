#!/usr/bin/env bash
set -e
F=/etc/containers/registries.conf.d/002-harbor.conf
echo "=== 现状 ==="
cat $F
cp -a $F ${F}.bak.$(date +%Y%m%d%H%M%S)
cat > $F <<'EOF'
# Harbor 统一走网关域名（2026-12-12：NodePort 30090 已收敛为 ClusterIP，不再使用 IP:NodePort）
[[registry]]
location = "harbor.corp.local"
insecure = false
EOF
echo
echo "=== 改后 ==="
cat $F
echo
echo "=== podman 验证 ==="
podman login harbor.corp.local -u admin -p "$(kubectl -n harbor get secret harbor-core -o jsonpath='{.data.HARBOR_ADMIN_PASSWORD}' | base64 -d)" --tls-verify=true 2>&1 | tail -1
podman pull -q harbor.corp.local/library/busybox:1.36 2>&1 | tail -1
podman rmi -f harbor.corp.local/library/busybox:1.36 >/dev/null 2>&1 || true
echo "  完成"