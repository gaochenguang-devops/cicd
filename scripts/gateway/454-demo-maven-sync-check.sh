#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/demo-maven || exit 1
git fetch -q origin
git checkout -q main
git reset -q --hard origin/main
echo "基于: $(git log --oneline -1)"
echo "=== 当前 NodePort 引用 ==="
grep -n "192\.168\.200\.12:3" Jenkinsfile | sed 's/^/  /' || echo "  无"
echo "=== 版本/审批相关行（确认没被误改）==="
grep -n "APP_VERSION\|input \|approval\|TAG" Jenkinsfile | head -12