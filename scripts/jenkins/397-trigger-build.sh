#!/bin/bash
# 触发 maven-demo 流水线，并等它跑完（或停在审批）
#
# 用法：
#   python scripts/tools/ssh_exec.py --script scripts/jenkins/397-trigger-build.sh
#   # 默认 dev + 部署
#
#   也可以直接带环境变量覆盖：
#   ENVIRONMENT=test DEPLOY=true ...（本脚本从环境读，ssh_exec 不支持传参，
#   所以改文件顶部的默认值，或复制一份改）
#
# 说明：
#   手工触发时没有 gitlabBranch，流水线走"用构建参数"的分支，
#   所以这里必须显式给 ENVIRONMENT 和 DEPLOY，否则是默认的 dev + 不部署。
set -uo pipefail

ENVIRONMENT=${ENVIRONMENT:-dev}
DEPLOY=${DEPLOY:-true}
WAIT_MAX=${WAIT_MAX:-900}

J='http://192.168.200.12:30088'
AU='breakglass:__JENKINS_BREAKGLASS_PASS__'
JOB=maven-demo-pipeline

CK=/tmp/trig-ck; rm -f $CK
C=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" \
    | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')

echo "=== 触发 $JOB（环境=$ENVIRONMENT 部署=$DEPLOY） ==="
code=$(curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $C" -o /dev/null -w '%{http_code}' -X POST \
  "$J/job/$JOB/buildWithParameters?ENVIRONMENT=$ENVIRONMENT&DEPLOY=$DEPLOY")
echo "  http=$code"
[ "$code" = "201" ] || { echo "  触发失败，先确认 job 存在、参数名对"; exit 1; }

sleep 8
BN=$(curl -s -u "$AU" "$J/job/$JOB/lastBuild/api/json?tree=number" \
     | python3 -c 'import sys,json;print(json.load(sys.stdin)["number"])')
echo "  构建号 #$BN"

echo
echo "=== 轮询（最长 ${WAIT_MAX}s） ==="
elapsed=0
while [ $elapsed -lt $WAIT_MAX ]; do
  st=$(curl -s -u "$AU" "$J/job/$JOB/$BN/api/json?tree=building,result" \
       | python3 -c 'import sys,json;d=json.load(sys.stdin);print("%s|%s" % (d["building"], d.get("result")))')
  building=${st%%|*}
  result=${st##*|}
  cur=$(curl -s -u "$AU" "$J/job/$JOB/$BN/consoleText" 2>/dev/null | grep -oE '\([①②③④⑤⑥⑦⑧][^)]*\)' | tail -1)
  printf "  +%03ds building=%s 当前阶段=%s\n" "$elapsed" "$building" "${cur:-初始化}"

  if [ "$building" = "False" ]; then
    echo "  最终结果：$result"
    break
  fi
  # 停在审批时也算"到了可人工介入的点"
  if curl -s -u "$AU" "$J/job/$JOB/$BN/consoleText" 2>/dev/null | grep -q 'Pipeline\] input'; then
    echo "  → 已停在审批节点，去 Jenkins 页面点 Proceed 或 Abort"
    break
  fi
  sleep 15
  elapsed=$((elapsed+15))
done

echo
echo "=== 日志关键行 ==="
curl -s -u "$AU" "$J/job/$JOB/$BN/consoleText" \
  | grep -nE '^\[mavenPackage\]|^\[fetchArtifact\] 校验通过|^\[helmDeploy\]|^\[publishToNexus\]|revision|healthz HTTP|Finished:|ERROR' | tail -15