#!/bin/bash
# 构建并推送带 helm 的 Jenkins agent 镜像
#
# 构建上下文在 manifests/jenkins/agent/（Containerfile + helm 二进制），
# 需要先把这两样传到服务器：
#   python scripts/tools/ssh_exec.py --put "C:\Users\morning\Desktop\cicd\manifests\jenkins\agent\Containerfile=>/root/agent-helm-build/Containerfile"
#   容器里的 helm 二进制从宿主机复制：cp /usr/local/bin/helm /root/agent-helm-build/helm
#
# 用法：python scripts/tools/ssh_exec.py --script scripts/jenkins/395-build-agent-helm.sh
set -uo pipefail

HARBOR=192.168.200.12:30090
SRC=harbor.corp.local/library/jenkins-agent:jdk21-maven-kubectl
DST=$HARBOR/library/jenkins-agent:jdk21-maven-kubectl-helm
BUILD=/root/agent-helm-build

echo "=== 准备构建上下文 ==="
mkdir -p "$BUILD"

if [ ! -f "$BUILD/helm" ]; then
  if [ -x /usr/local/bin/helm ]; then
    cp /usr/local/bin/helm "$BUILD/helm"
    echo "  已从宿主机复制 helm：$(/usr/local/bin/helm version --short)"
  else
    echo "  !! 找不到 /usr/local/bin/helm，请手工放到 $BUILD/helm"
    exit 1
  fi
fi

if [ ! -f "$BUILD/Containerfile" ]; then
  cat > "$BUILD/Containerfile" <<'EOF'
FROM harbor.corp.local/library/jenkins-agent:jdk21-maven-kubectl
COPY --chmod=755 helm /usr/local/bin/helm
RUN helm version --short
EOF
  echo "  已生成最小 Containerfile"
fi

ls -lh "$BUILD"
echo "  helm 是否静态链接：$(ldd "$BUILD/helm" 2>&1 | head -1)"

echo
echo "=== 登录 Harbor ==="
echo '__HARBOR_ADMIN_PASS__' | podman login "$HARBOR" -u '__HARBOR_ADMIN_USER__' --password-stdin --tls-verify=false 2>&1 | tail -1

echo
echo "=== 构建 ==="
podman build -t "$DST" "$BUILD" 2>&1 | tail -8

echo
echo "=== 推送 ==="
podman push --tls-verify=false "$DST" 2>&1 | tail -3

echo
echo "=== 结果 ==="
podman images | grep 'jenkins-agent' | head -5
echo "  目标镜像：$DST"