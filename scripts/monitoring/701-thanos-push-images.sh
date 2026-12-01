#!/bash
set -eu
HARBOR=harbor.corp.local
echo "== login =="
podman login -u "admin" -p "__HARBOR_ADMIN_PASS__" --tls-verify=false "$HARBOR"
for pair in "quay.io/thanos/thanos:v0.36.1 library/thanos:v0.36.1" \
            "docker.io/bitnamilegacy/minio:latest library/minio:bitnami" \
            "docker.io/bitnamilegacy/minio-client:latest library/minio-client:bitnami"; do
  src="${pair% *}"; dst="${pair#* }"
  echo "== $src -> $HARBOR/$dst"
  podman tag "$src" "$HARBOR/$dst"
  podman push --tls-verify=false -q "$HARBOR/$dst"
done
echo "== 结果 =="
podman images | grep -E 'harbor.corp.local/library/(thanos|minio)'
