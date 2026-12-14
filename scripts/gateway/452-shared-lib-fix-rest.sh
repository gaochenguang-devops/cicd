#!/usr/bin/env bash
set -uo pipefail
echo "=== 1) containerd 能否按 harbor.corp.local 拉取 ==="
crictl -r unix:///run/containerd/containerd.sock pull harbor.corp.local/library/busybox:1.36 2>&1 | tail -1
echo
cd /root/jenkins-src/shared-library || exit 1
echo "=== 2) 修剩下三处 ==="
sed -i "s#192.168.200.12:30090#harbor.corp.local#g" vars/checkImageScan.groovy vars/helmDeploy.groovy
sed -i "s#http://192.168.200.12:30092#http://artifactory-router.artifactory.svc.cluster.local:8082#g" vars/fetchArtifact.groovy
grep -rn "192\.168\.200\.12:3" --include=*.groovy . | sed 's/^/  残留: /' || echo "  groovy 已无 NodePort 引用"
echo
git add -A
git -c user.name=root -c user.email=root@corp.local commit -q -m "fix: 补齐 checkImageScan/fetchArtifact/helmDeploy 的地址（上一提交漏掉）

- checkImageScan -> harbor.corp.local
- fetchArtifact -> artifactory-router.artifactory.svc.cluster.local:8082
- helmDeploy 默认 imageRepository -> harbor.corp.local/apps/<app>"
git push -q origin HEAD:main 2>&1 | tail -2
echo "远端 HEAD: $(git log --oneline -1 origin/main)"