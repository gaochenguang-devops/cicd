#!/bin/bash
# 用法: bash /root/.ci/st.sh [buildNo]
J=http://192.168.200.12:30088
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
N="${1:-}"

echo "--- job ---"
curl -s -u "$AU" "$J/job/maven-demo-pipeline/api/json?tree=nextBuildNumber,lastBuild%5Bnumber,building,result%5D" \
  | sed 's/,"/\n  "/g'
echo ""
echo "--- queue ---"
curl -s -u "$AU" "$J/queue/api/json?tree=items%5Bid,why,inQueueSince%5D" | head -c 600
echo ""

if [ -n "$N" ]; then
  echo "--- build $N ---"
  curl -s -u "$AU" "$J/job/maven-demo-pipeline/$N/api/json?tree=number,building,result,description,actions%5B_class%5D" \
    | python3 -c 'import sys,json;d=json.load(sys.stdin);print("number",d.get("number"));print("building",d.get("building"));print("result",d.get("result"));print("desc",d.get("description"))' 2>/dev/null \
    || curl -s -u "$AU" "$J/job/maven-demo-pipeline/$N/api/json?tree=number,building,result,description"
  echo ""
  echo "--- last log lines ---"
  curl -s -u "$AU" "$J/job/maven-demo-pipeline/$N/consoleText" | tail -25
fi