#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/demo-maven || exit 1
git reset -q --hard origin/main

sed -i "s#HARBOR_HOST = '192.168.200.12:30090'#HARBOR_HOST = 'harbor.corp.local'#" Jenkinsfile
sed -i "s#SONAR_HOST  = 'http://192.168.200.12:30091'#SONAR_HOST  = 'http://sonarqube.sonar.svc.cluster.local:9000'#" Jenkinsfile
sed -i "s#NEXUS_REPO  = 'http://192.168.200.12:30881/repository/maven-public'#NEXUS_REPO  = 'http://nexus.nexus.svc.cluster.local:8081/repository/maven-public'#" Jenkinsfile

echo "=== 改后 ==="
grep -n "HARBOR_HOST\|SONAR_HOST\|NEXUS_REPO" Jenkinsfile | head -6
echo "=== 残留检查 ==="
grep -n "192\.168\.200\.12:3" Jenkinsfile || echo "  Jenkinsfile 已无 NodePort 引用"

git add Jenkinsfile
git -c user.name=root -c user.email=root@corp.local commit -q -m "fix(pipeline): 入口收敛后改用域名/集群内地址

- HARBOR_HOST 192.168.200.12:30090 -> harbor.corp.local
- SONAR_HOST  30091 -> sonarqube.sonar.svc.cluster.local:9000
- NEXUS_REPO  30881 -> nexus.nexus.svc.cluster.local:8081
背景：2026-12-12 14 个 NodePort 类型 Service 已收敛为 ClusterIP，旧地址不可达。"
git push -q origin HEAD:main
echo "main HEAD: $(git log --oneline -1 origin/main)"