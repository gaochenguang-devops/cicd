#!/usr/bin/env bash
# 把 MR 门禁流水线需要的 CI 变量写进 demo-maven 项目（masked）
set -uo pipefail
GL=http://192.168.200.12/api/v4
H="PRIVATE-TOKEN: __GITLAB_PAT__"
PROJ=4

put_var() {
  local key=$1 val=$2
  local code
  code=$(curl -s -o /tmp/v.json -w '%{http_code}' -X POST -H "$H" "$GL/projects/$PROJ/variables" \
    --data-urlencode "key=$key" --data-urlencode "value=$val" \
    --data "masked=true&protected=false&environment_scope=*")
  if [ "$code" = "201" ]; then
    echo "  + $key 已创建"
  else
    # 已存在则更新
    code=$(curl -s -o /tmp/v.json -w '%{http_code}' -X PUT -H "$H" "$GL/projects/$PROJ/variables/$key" \
      --data-urlencode "value=$val" --data "masked=true")
    echo "  ~ $key 更新 code=$code"
  fi
}

put_var NEXUS_USER "svc-jenkins"
put_var NEXUS_PASS '__NEXUS_SVC_PASS__'
put_var SONAR_TOKEN "__SONAR_CI_TOKEN__"
put_var GITLAB_API_TOKEN "__GITLAB_PAT__"

echo "== 现有变量"
curl -s -H "$H" "$GL/projects/$PROJ/variables" | python3 -c "
import json,sys
for v in json.load(sys.stdin): print(' ', v['key'], 'masked='+str(v['masked']))
"