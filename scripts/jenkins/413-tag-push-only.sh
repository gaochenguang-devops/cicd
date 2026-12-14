#!/bin/bash
# 1) GitLab webhook 只订阅 tag push 事件（分支 push 不再发请求）
# 2) Jenkins 触发器回到 All，靠 SCM branches=refs/tags/* 兜底（NameBasedFilter 空 filter 状态不可靠）
set -u
J="http://192.168.200.12:30088"
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
T=$(cat /root/.ci/pat)
CK=/tmp/jck4.txt

echo "=== 1. 当前 webhook ==="
curl -s --header "PRIVATE-TOKEN: $T" "http://127.0.0.1/api/v4/projects/4/hooks" | python3 -c "
import json,sys
for h in json.load(sys.stdin):
    print(h['id'], h['url'], 'push=',h['push_events'], 'tag_push=',h['tag_push_events'], 'mr=',h.get('merge_requests_events'))
"

echo "=== 2. 只保留 tag push 事件 ==="
for ID in $(curl -s --header "PRIVATE-TOKEN: $T" "http://127.0.0.1/api/v4/projects/4/hooks" | python3 -c "
import json,sys
print(' '.join(str(h['id']) for h in json.load(sys.stdin) if '30088' in h['url']))
"); do
  curl -s --request PUT --header "PRIVATE-TOKEN: $T" \
    --data "push_events=false" --data "tag_push_events=true" \
    --data "merge_requests_events=false" --data "enable_ssl_verification=false" \
    "http://127.0.0.1/api/v4/projects/4/hooks/$ID" \
    | python3 -c "
import json,sys
h=json.load(sys.stdin)
print(' updated id=',h.get('id'),'push=',h.get('push_events'),'tag_push=',h.get('tag_push_events'))
"
done

echo "=== 3. 触发器类型回到 All ==="
CRUMB=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | sed 's/.*"crumb":"\([^"]*\)".*/\1/')
cat > /tmp/fix4.groovy <<'GROOVY'
import com.dabsquared.gitlabjenkins.trigger.filter.BranchFilterType
def j = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
def t = j.getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
t.setBranchFilterType(BranchFilterType.All)
j.save()
Jenkins.instance.reload()
def t2 = Jenkins.instance.getItemByFullName('maven-demo-pipeline')
    .getTriggers().values().find { it.getClass().getName().contains('GitLabPushTrigger') }
println "AFTER filter_type=" + t2.getBranchFilterType() + " branches=" +
  Jenkins.instance.getItemByFullName('maven-demo-pipeline').getDefinition().getScm().getBranches().collect { it.getName() }.join('|')
GROOVY
curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" --data-urlencode "script@/tmp/fix4.groovy" "$J/scriptText"
echo ""