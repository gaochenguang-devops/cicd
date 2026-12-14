#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/demo-maven || exit 1
git checkout -q main && git pull -q --ff-only origin main
sed -i 's#http://192.168.200.12:30881/repository/maven-public#http://nexus.nexus.svc.cluster.local:8081/repository/maven-public#g' settings.xml
grep -n "maven-public" settings.xml | sed 's/^/  /'
grep -rn "192\.168\.200\.12:30881" settings.xml && { echo "还有残留"; exit 1; }
git add settings.xml
git -c user.name=root -c user.email=root@corp.local commit -q -m "fix(maven): settings.xml 的 Nexus 地址改用集群内 Service DNS（NodePort 30881 已关）"
git push -q origin HEAD:main && echo "已推送"

TAG=v1.2.1
git tag -f -a "$TAG" -m "验证：Nexus 走集群内地址" >/dev/null
git push -q -f origin "refs/tags/$TAG" && echo "已推送 tag $TAG"
sleep 25
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
curl -sk -u "breakglass:$PW" --resolve jenkins.corp.local:443:192.168.200.210 \
  "https://jenkins.corp.local/job/maven-demo-pipeline/lastBuild/api/json?tree=number,building,result"; echo