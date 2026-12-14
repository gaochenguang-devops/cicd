#!/bin/bash
# 关掉 lightweight checkout（带 CSRF crumb + cookie）
set -u
J="http://192.168.200.12:30088"
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
CK=/tmp/jck6.txt
F=/tmp/cfg-job.xml

CRUMB=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | sed 's/.*"crumb":"\([^"]*\)".*/\1/')
echo "crumb_len=${#CRUMB}"

curl -s -b $CK -u "$AU" "$J/job/maven-demo-pipeline/config.xml" > $F
echo "before: $(grep -o '<lightweight>[a-z]*</lightweight>' $F)"
sed -i 's#<lightweight>true</lightweight>#<lightweight>false</lightweight>#' $F

CODE=$(curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" -H "Content-Type: application/xml" \
  --data-binary @$F -o /tmp/cfg-resp.txt -w '%{http_code}' \
  "$J/job/maven-demo-pipeline/config.xml")
echo "post_code=$CODE"
if [ "$CODE" != "200" ]; then
  echo "--- resp head ---"
  grep -oE "<h2>[^<]*</h2>|<pre[^>]*>[^<]{0,600}" /tmp/cfg-resp.txt | head -5
  grep -oE "Exception|Error[^<]{0,120}" /tmp/cfg-resp.txt | head -5
fi

curl -s -u "$AU" "$J/job/maven-demo-pipeline/config.xml" > /tmp/cfg-back.xml
echo "readback: $(grep -o '<lightweight>[a-z]*</lightweight>' /tmp/cfg-back.xml)"
echo "branchspecs: $(grep -o '<name>[^<]*</name>' /tmp/cfg-back.xml | tr '\n' ' ')"