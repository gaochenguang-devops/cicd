#!/bin/bash
# 修复 maven-demo-pipeline 的 SCM/触发器配置：
#   1) branchSpec 增加 refs/tags/*，否则 tag push 触发的构建会去 main 找 Jenkinsfile
#   2) 恢复 GitLabPushTrigger（job 的 <triggers/> 当前是空的，webhook 打过来不会起构建）
# token 取 GitLab 上已存在的 hook（id=3），保证两边一致，不重新生成。
set -uo pipefail
J='http://192.168.200.12:30088'
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
CK=/tmp/jck400; rm -f $CK
CRUMB=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')
[ -n "$CRUMB" ] || { echo "[400] 拿不到 crumb"; exit 1; }

# 1) 从 GitLab 取 webhook token（不打印）
T=$(cat /root/.ci/pat)
curl -s --header "PRIVATE-TOKEN: $T" "http://127.0.0.1/api/v4/projects/4/hooks/3" \
  | python3 -c "import json,sys;d=json.load(sys.stdin);t=d.get('token') or '';open('/root/.ci/wh_token','w').write(t);print('[400] webhook token 长度',len(t))"
chmod 600 /root/.ci/wh_token

# 2) 拉当前配置并打补丁
curl -s -u "$AU" -o /tmp/job-new.xml "$J/job/maven-demo-pipeline/config.xml"
cp /tmp/job-new.xml /root/.ci/job-config-before-400.xml

python3 - <<'PY'
import pathlib
from xml.sax.saxutils import escape

p = pathlib.Path('/tmp/job-new.xml')
s = p.read_text(encoding='utf-8')
tok = escape(pathlib.Path('/root/.ci/wh_token').read_text().strip(), {'"': '&quot;'})

if 'refs/tags/*' not in s:
    old = """      <branches>
        <hudson.plugins.git.BranchSpec>
          <name>*/main</name>
        </hudson.plugins.git.BranchSpec>
      </branches>"""
    new = """      <branches>
        <hudson.plugins.git.BranchSpec>
          <name>*/main</name>
        </hudson.plugins.git.BranchSpec>
        <hudson.plugins.git.BranchSpec>
          <name>refs/tags/*</name>
        </hudson.plugins.git.BranchSpec>
      </branches>"""
    if old not in s:
        raise SystemExit('[400] branches 段没匹配到，人工确认')
    s = s.replace(old, new, 1)
    print('[400] branches 已加 refs/tags/*')
else:
    print('[400] branches 已包含 refs/tags/*')

if '<com.dabsquared.gitlabjenkins.GitLabPushTrigger' not in s:
    if '<triggers/>' not in s:
        raise SystemExit('[400] triggers 不是空标签，人工确认')
    trig = """  <triggers>
    <com.dabsquared.gitlabjenkins.GitLabPushTrigger plugin="gitlab-plugin">
      <spec></spec>
      <triggerOnPush>true</triggerOnPush>
      <triggerOnMergeRequest>false</triggerOnMergeRequest>
      <branchFilterType>All</branchFilterType>
      <includeBranchesSpec></includeBranchesSpec>
      <excludeBranchesSpec></excludeBranchesSpec>
      <secretToken>%s</secretToken>
      <triggerOnNoteRequest>false</triggerOnNoteRequest>
    </com.dabsquared.gitlabjenkins.GitLabPushTrigger>
  </triggers>""" % tok
    s = s.replace('<triggers/>', trig, 1)
    print('[400] 已恢复 GitLabPushTrigger')
else:
    print('[400] 触发器已存在')

p.write_text(s, encoding='utf-8')
print('[400] 新配置字节数', len(s.encode('utf-8')))
PY

# 3) 提交配置
curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" -H 'Content-Type: application/xml; charset=UTF-8' \
  --data-binary @/tmp/job-new.xml -o /tmp/up-out.txt -w '[400] update=%{http_code}\n' \
  "$J/job/maven-demo-pipeline/config.xml"
head -c 400 /tmp/up-out.txt; echo

# 4) 回读确认（不回显 token 本身）
echo "=== 回读 ==="
curl -s -u "$AU" "$J/job/maven-demo-pipeline/config.xml" > /tmp/job-after.xml
grep -o '<name>[^<]*</name>' /tmp/job-after.xml | head -6
grep -c 'GitLabPushTrigger' /tmp/job-after.xml
grep -c '<secretToken>[^<]\+</secretToken>' /tmp/job-after.xml