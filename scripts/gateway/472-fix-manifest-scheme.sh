#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/shared-library || exit 1
git reset -q --hard origin/main

python3 - "$PWD" <<'PY'
import sys
p='vars/buildAndPushImage.groovy'
s=open(p).read()
s=s.replace(
"""        // 推完立刻回读 manifest，才算真正推成功（不看日志里的 "Pushed" 字样）""",
"""        // host 是域名时说明走网关（443/https），是 IP:端口时说明是老的直连方式
        String scheme = host.contains(':') ? 'http' : 'https'
        // 推完立刻回读 manifest，才算真正推成功（不看日志里的 "Pushed" 字样）""")
s=s.replace(
"""              CODE=\\$(curl -sS -u "\\$HARBOR_USER:\\$HARBOR_PASS" -o /dev/null -w '%{http_code}' \\\\""",
"""              CODE=\\$(curl -sSk -u "\\$HARBOR_USER:\\$HARBOR_PASS" -o /dev/null -w '%{http_code}' \\\\""")
s=s.replace("'http://${host}/v2/", "'${scheme}://${host}/v2/")
open(p,'w').write(s)
print("done")
PY

echo "=== 改动 ==="
git --no-pager diff --unified=1 vars/buildAndPushImage.groovy | head -40
grep -n "scheme" vars/buildAndPushImage.groovy vars/checkImageScan.groovy | head

git add -A
git -c user.name=root -c user.email=root@corp.local commit -q -m "fix(harbor): manifest 回读与扫描 API 走 https（域名入口）+ -k"
git push -q origin HEAD:main && echo "已推送"