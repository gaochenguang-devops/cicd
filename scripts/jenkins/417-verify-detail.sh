#!/bin/bash
set -u
J=http://192.168.200.12:30088
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
T=$(cat /root/.ci/pat)

echo "=== ⑨ 确认过程（含 input 行为） ==="
sed -n '1413,1470p' /tmp/b77.log | grep -vE '^\[Pipeline\]' | head -30

echo ""
echo "=== 构建耗时 ==="
curl -s -u "$AU" "$J/job/maven-demo-pipeline/77/api/json?tree=duration,startTimeInMillis" | python3 -c "
import sys,json,datetime
d=json.load(sys.stdin)
print('duration_s', round(d['duration']/1000,1))
print('start', datetime.datetime.fromtimestamp(d['startTimeInMillis']/1000))
"

echo ""
echo "=== Harbor 镜像 1.0.9 ==="
CRED=$(cat /root/.ci/harbor_robot)
curl -s -u "$CRED" "http://192.168.200.12:30090/api/v2.0/projects/apps/repositories/maven-demo/artifacts?page_size=6&with_tag=true&with_scan_overview=true" \
  | python3 -c "
import sys,json
try:
    d=json.load(sys.stdin)
except Exception as e:
    print('parse_err', e); sys.exit()
for a in d:
    tags=[t['name'] for t in (a.get('tags') or [])]
    so=(a.get('scan_overview') or {})
    sev='-'
    for k,v in so.items():
        sev=v.get('summary',{}).get('summary',{})
        break
    print(a.get('digest','')[:19], a.get('size'), tags, sev)
"