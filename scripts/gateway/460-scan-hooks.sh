#!/usr/bin/env bash
set -uo pipefail
TOK=__GITLAB_PAT__
G=http://192.168.200.12/api/v4
echo "=== 1) 宿主是否信任 jenkins.corp.local（决定能否用 https 回调）==="
curl -s -o /dev/null -w "  https 状态=%{http_code}（000=证书/解析问题）\n" https://jenkins.corp.local/ --max-time 8
getent hosts jenkins.corp.local || echo "  /etc/hosts 无 jenkins.corp.local（GitLab 回调要靠这个解析）"

echo
echo "=== 2) 所有项目里指向 NodePort 的 webhook ==="
for p in $(curl -s -H "PRIVATE-TOKEN: $TOK" "$G/projects?per_page=100&simple=true" | python3 -c 'import sys,json;[print(x["id"]) for x in json.load(sys.stdin)]'); do
  curl -s -H "PRIVATE-TOKEN: $TOK" "$G/projects/$p/hooks" | python3 -c "
import sys,json
for h in json.load(sys.stdin):
    if ':3' in h['url'] and '192.168.200.12:3' in h['url']:
        print(' ', h['id'], h['url'])
" 2>/dev/null | sed "s/^/  project=$p/" 2>/dev/null
done