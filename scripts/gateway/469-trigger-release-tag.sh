#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/demo-maven
TAG=v1.2.0
git tag -f -a "$TAG" -m "入口收敛后验证发版" >/dev/null
git push -q -f origin "refs/tags/$TAG" && echo "已推送 $TAG"
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
R="--resolve jenkins.corp.local:443:192.168.200.210"
API="https://jenkins.corp.local/job/maven-demo-pipeline"
sleep 20
curl -sk -u "breakglass:$PW" $R "$API/lastBuild/api/json?tree=number,building,result" ; echo