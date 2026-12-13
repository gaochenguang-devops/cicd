#!/usr/bin/env bash
# 把 Kiali 镜像从 quay.io 转存到 Harbor（节点没有 docker daemon，用 podman）
set -uo pipefail
REG=harbor.corp.local
IMG_SRC=quay.io/kiali/kiali:v2.36.0
IMG_DST=$REG/apps/kiali:v2.36.0
USER_NAME='robot$apps+ci-builder'
PASS='__HARBOR_ROBOT_CI_SECRET__'

echo "=== 1) 登录 Harbor ==="
podman login --tls-verify=false -u "$USER_NAME" -p "$PASS" "$REG" || exit 1

echo "=== 2) 从 quay.io 拉取（首次约 200MB，耐心等）==="
podman pull "$IMG_SRC" || exit 1

echo "=== 3) 打标签并推送 ==="
podman tag "$IMG_SRC" "$IMG_DST"
podman push --tls-verify=false "$IMG_DST" || exit 1

echo "=== 4) 核对 Harbor 里的 manifest ==="
curl -sk -u "$USER_NAME:$PASS" \
 "https://$REG/api/v2.0/projects/apps/repositories/kiali/artifacts?page_size=5" \
 | python3 -c 'import sys,json
for a in json.load(sys.stdin):
    print("  digest:", a["digest"][:25], "| tags:", [t["name"] for t in (a.get("tags") or [])], "| size:", round(a["size"]/1048576,1), "MB")'