#!/usr/bin/env bash
set -uo pipefail
W=/root/work/jsl
rm -rf $W
git clone -q http://192.168.200.12/root/jenkins-shared-library.git $W 2>&1 | tail -2
cd $W
echo "=== 分支与最近提交 ==="
git log --oneline -3
echo
echo "=== 引用 NodePort 的位置 ==="
grep -rn "192\.168\.200\.12:3" --include=*.groovy --include=*.txt --include=*.md . | sed 's/^/  /'
echo
echo "=== 引用 sonar/artifactory/harbor 的变量定义 ==="
grep -rn "sonar\|artifactory\|harbor" src/com/corp/platform/Defaults.groovy 2>/dev/null | head -30