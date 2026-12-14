#!/bin/bash
# 让 maven-demo-pipeline 能被 tag push 触发：branchSpec 从 */main 扩成 */main + refs/tags/*
# 为什么要加：GitLab tag push 触发构建时，Jenkins 用 SCM 解析 Jenkinsfile；
# 只有 */main 时它会去 main 上找 Jenkinsfile，检出的也就不一定是 tag 指向的提交。
set -uo pipefail
J='http://192.168.200.12:30088'
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
CK=/tmp/jck399; rm -f $CK
CRUMB=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')
[ -n "$CRUMB" ] || { echo "[399] 拿不到 crumb，检查 breakglass 口令"; exit 1; }

STAMP=$(date +%Y%m%d-%H%M%S)
curl -s -u "$AU" -o /tmp/job-cur.xml "$J/job/maven-demo-pipeline/config.xml"
cp /tmp/job-cur.xml "/root/.ci/job-config-backup-$STAMP.xml"
echo "[399] 已备份到 /root/.ci/job-config-backup-$STAMP.xml（$(wc -c < /tmp/job-cur.xml) 字节）"

python3 - <<'PY'
import pathlib
p = pathlib.Path('/tmp/job-cur.xml')
s = p.read_text(encoding='utf-8')
if 'refs/tags/*' in s:
    print('[399] 已包含 refs/tags/*，不重复改')
else:
    old = '<hudson.plugins.git.BranchSpec><name>*/main</name></hudson.plugins.git.BranchSpec>'
    new = old + '\n        <hudson.plugins.git.BranchSpec><name>refs/tags/*</name></hudson.plugins.git.BranchSpec>'
    if old not in s:
        raise SystemExit('[399] 没找到 */main 的 BranchSpec，人工确认 config.xml 结构')
    p.write_text(s.replace(old, new, 1), encoding='utf-8')
    print('[399] 已加入 refs/tags/*')
PY

echo "[399] 当前 BranchSpec："
grep -o '<hudson.plugins.git.BranchSpec><name>[^<]*</name>' /tmp/job-cur.xml | sed 's/.*<name>//; s/<\/name>//'

curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" -H 'Content-Type: application/xml' \
  --data-binary @/tmp/job-cur.xml -o /dev/null -w '[399] update=%{http_code}\n' \
  "$J/job/maven-demo-pipeline/config.xml"

echo "[399] 回读确认："
curl -s -u "$AU" "$J/job/maven-demo-pipeline/config.xml" | grep -o '<hudson.plugins.git.BranchSpec><name>[^<]*</name>' | sed 's/.*<name>//; s/<\/name>//'