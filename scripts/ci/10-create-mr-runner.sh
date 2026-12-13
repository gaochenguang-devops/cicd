#!/usr/bin/env bash
# 为 demo-maven 创建专用 GitLab Runner（shell 执行器，跑在节点宿主机上）
set -uo pipefail
GL=http://192.168.200.12
TOKEN_HDR="PRIVATE-TOKEN: __GITLAB_PAT__"
PROJ=4

echo "== 创建项目级 runner"
RESP=$(curl -s -X POST -H "$TOKEN_HDR" "$GL/api/v4/user/runners" \
  --data "runner_type=project_type&project_id=$PROJ&description=demo-maven-shell&tag_list=demo-maven&run_untagged=true")
echo "$RESP" | head -c 300; echo
RTOK=$(echo "$RESP" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("token",""))')
[ -z "$RTOK" ] && { echo "创建失败"; exit 1; }
echo "runner token=${RTOK:0:12}..."

echo "== 注册到本机 gitlab-runner"
gitlab-runner register --non-interactive \
  --url "$GL/" \
  --token "$RTOK" \
  --executor shell \
  --description demo-maven-shell \
  --tag-list demo-maven 2>&1 | tail -5

echo "== 校验"
sleep 3
curl -s -H "$TOKEN_HDR" "$GL/api/v4/projects/$PROJ/runners" | python3 -c "
import json,sys
for r in json.load(sys.stdin):
    print(\" id=\",r[\"id\"],\"desc=\",r[\"description\"],\"online=\",r.get(\"online\"),\"tags=\",r.get(\"tag_list\"))
"