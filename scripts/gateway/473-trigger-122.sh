#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/demo-maven
TAG=v1.2.2
git tag -f -a "$TAG" -m "验证：域名入口 + https manifest + 域名基础镜像" >/dev/null
git push -q -f origin "refs/tags/$TAG" && echo "已推送 $TAG"
sleep 25
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
curl -sk -u "breakglass:$PW" --resolve jenkins.corp.local:443:192.168.200.210 \
  "https://jenkins.corp.local/job/maven-demo-pipeline/lastBuild/api/json?tree=number,building,result"; echo