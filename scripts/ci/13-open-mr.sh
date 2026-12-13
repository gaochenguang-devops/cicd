#!/usr/bin/env bash
# 开 MR 并开启「流水线必须成功才能合并」
set -uo pipefail
GL=http://192.168.200.12/api/v4
H="PRIVATE-TOKEN: __GITLAB_PAT__"

echo "== 1) 开启合并检查"
curl -s -X PUT -H "$H" "$GL/projects/4" \
  --data "only_allow_merge_if_pipeline_succeeds=true&only_allow_merge_if_all_discussions_are_resolved=false" \
  -o /tmp/proj.json
python3 -c "
import json;d=json.load(open('/tmp/proj.json'))
print('  only_allow_merge_if_pipeline_succeeds =', d.get('only_allow_merge_if_pipeline_succeeds'))"

echo "== 2) 创建 MR"
MR=$(curl -s -X POST -H "$H" "$GL/projects/4/merge_requests" \
  --data-urlencode "source_branch=feature/mr-gate" \
  --data-urlencode "target_branch=main" \
  --data-urlencode "title=ci: 新增 MR 门禁流水线（编译/单测/Sonar）" \
  --data-urlencode "description=验证 MR 门禁：提交后自动跑 code-check / unit-test / sonar-scan，结果回写本页。")
echo "$MR" | python3 -c "
import json,sys;d=json.load(sys.stdin)
print('  MR !%s %s -> %s' % (d.get('iid'), d.get('source_branch'), d.get('target_branch')))
print('  web_url:', d.get('web_url'))"