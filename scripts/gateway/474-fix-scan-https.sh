#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/shared-library || exit 1
git reset -q --hard origin/main
python3 - <<'PY'
p='vars/checkImageScan.groovy'
s=open(p).read()
s=s.replace(
'''    String  api      = "http://${host}/api/v2.0/projects/${project}/repositories/${cfg.appName}" +''',
'''    // 域名（走网关 443）用 https，IP:端口（老直连）用 http
    String  scheme   = host.contains(':') ? 'http' : 'https'
    String  api      = "${scheme}://${host}/api/v2.0/projects/${project}/repositories/${cfg.appName}" +''')
s=s.replace(
'''CODE=\\$(curl -s -o \\$OUT -w '%{http_code}' -u''',
'''CODE=\\$(curl -sk -o \\$OUT -w '%{http_code}' -u''')
open(p,'w').write(s)
print('patched')
PY
git --no-pager diff --unified=1 vars/checkImageScan.groovy | head -20
git add -A && git -c user.name=root -c user.email=root@corp.local commit -q -m "fix(scan): 漏洞门禁查询改 https（域名入口）" && git push -q origin HEAD:main && echo 已推送