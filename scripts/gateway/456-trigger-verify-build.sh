#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/demo-maven || exit 1
SHA=$(git rev-parse --short=10 HEAD)
TAG="v1.1.0-${SHA}"
echo "=== 现有 tag ==="; git tag --sort=-creatordate | head -3
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  echo "tag $TAG 已存在，跳过创建"
else
  git tag -a "$TAG" -m "验证入口收敛后的流水线：$SHA" && echo "已建 tag $TAG"
fi
git push -q origin "refs/tags/$TAG" && echo "已推送 tag $TAG（触发 webhook）"

echo
echo "=== 等 Jenkins 接单（最多 60s）==="
PW=$(kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath="{.data.BREAKGLASS_PASS}" | base64 -d)
for i in $(seq 1 12); do
  sleep 5
  Q=$(kubectl -n jenkins exec deploy/jenkins -c jenkins -- curl -s -u "breakglass:$PW" "http://localhost:8080/job/maven-demo-pipeline/api/json?tree=builds[number,building,result]&depth=1" 2>/dev/null)
  echo "$Q" | head -c 300; echo
  case "$Q" in *'"building":true'*) echo "  已有构建在跑"; break ;; esac
done