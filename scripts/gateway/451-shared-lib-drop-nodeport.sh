#!/usr/bin/env bash
# 在最新 origin/main 上重做一次替换（避免 rebase 冲突）
set -uo pipefail
cd /root/jenkins-src/shared-library || exit 1
git rebase --abort 2>/dev/null
git reset -q --hard origin/main
git clean -qfd
echo "基于: $(git log --oneline -1)"

sed -i "s#192.168.200.12:30090#harbor.corp.local#g" src/com/corp/platform/Defaults.groovy vars/buildAndPushImage.groovy
sed -i "s#http://192.168.200.12:30091#http://sonarqube.sonar.svc.cluster.local:9000#g" src/com/corp/platform/Defaults.groovy vars/sonarScan.groovy
sed -i "s#http://192.168.200.12:30092#http://artifactory-router.artifactory.svc.cluster.local:8082#g" src/com/corp/platform/Defaults.groovy vars/publishArtifact.groovy

echo "=== 结果 ==="
grep -rn "harbor.corp.local\|sonarqube.sonar.svc\|artifactory-router.artifactory.svc" src vars | sed 's/^/  /'
echo "=== 仍有 NodePort 的地方（应只有历史文档）==="
grep -rn "192\.168\.200\.12:3" --include=*.groovy . | sed 's/^/  /' || echo "  无"

git add -A
git -c user.name=root -c user.email=root@corp.local commit -q -m "fix: 入口收敛后改用域名/集群内地址，不再依赖 NodePort

- Harbor 192.168.200.12:30090 -> harbor.corp.local（Jib 已开 allowInsecureRegistries）
- Sonar 30091 -> sonarqube.sonar.svc.cluster.local:9000
- Artifactory 30092 -> artifactory-router.artifactory.svc.cluster.local:8082
背景：2026-12-12 14 个 NodePort 类型 Service 已收敛为 ClusterIP。"
git push -q origin HEAD:main 2>&1 | tail -2
echo "远端 HEAD: $(git log --oneline -1 origin/main)"