#!/usr/bin/env bash
# 触发 v1.2.4 全链路（Trivy 漏洞库修好后的第一次完整跑）
set -uo pipefail
cd /root/jenkins-src/demo-maven
git fetch -q origin
git reset -q --hard origin/main
TAG=v1.2.4
git tag -f -a "$TAG" -m "全链路验收：Trivy 库改域名" >/dev/null
git push -q -f origin "refs/tags/$TAG" && echo "已推送 $TAG ($(git rev-parse --short HEAD))"
sleep 20
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data.BREAKGLASS_PASS}' | base64 -d)
curl -sk -u "breakglass:$PW" --resolve jenkins.corp.local:443:192.168.200.210 \
  "https://jenkins.corp.local/job/maven-demo-pipeline/lastBuild/api/json?tree=number,building,result,displayName"; echo