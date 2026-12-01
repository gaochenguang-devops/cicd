#!/bin/bash
set -uo pipefail
J='http://192.168.200.12:30088'
AU='breakglass:__JENKINS_BREAKGLASS_PASS__'
CK=/tmp/jck5; rm -f $CK
CRUMB=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')

# GitLab 触发器属于任务配置，不进代码仓：token 从这里读（.env 或环境变量），落库时 Jenkins 加密存储。
# 用法：GITLAB_WEBHOOK_TOKEN=glwh-xxx bash 368-create-job.sh
: "${GITLAB_WEBHOOK_TOKEN:?需要 GITLAB_WEBHOOK_TOKEN（.env 里的同名变量）}"

cat > /tmp/job.xml <<'XML'
<?xml version='1.1' encoding='UTF-8'?>
<flow-definition plugin="workflow-job">
  <description>平台标准流水线：push 触发 → 代码拉取 → Sonar 扫描 → Maven 打包 → Kaniko 构建镜像 → 推 Harbor/Artifactory → 按分支/tag 部署（dev/test 直发，main/tag 过生产审批）</description>
  <keepDependencies>false</keepDependencies>
  <properties/>
  <definition class="org.jenkinsci.plugins.workflow.cps.CpsScmFlowDefinition" plugin="workflow-cps">
    <scm class="hudson.plugins.git.GitSCM" plugin="git">
      <configVersion>2</configVersion>
      <userRemoteConfigs>
        <hudson.plugins.git.UserRemoteConfig>
          <url>http://192.168.200.12/root/demo-maven.git</url>
          <credentialsId>gitlab-pat</credentialsId>
        </hudson.plugins.git.UserRemoteConfig>
      </userRemoteConfigs>
      <branches>
        <hudson.plugins.git.BranchSpec><name>*/main</name></hudson.plugins.git.BranchSpec>
      </branches>
      <doGenerateSubmoduleConfigurations>false</doGenerateSubmoduleConfigurations>
      <extensions/>
    </scm>
    <scriptPath>Jenkinsfile</scriptPath>
    <lightweight>true</lightweight>
  </definition>
  <triggers>
    <com.dabsquared.gitlabjenkins.GitLabPushTrigger plugin="gitlab-plugin">
      <spec></spec>
      <triggerOnPush>true</triggerOnPush>
      <triggerOnMergeRequest>false</triggerOnMergeRequest>
      <branchFilterType>All</branchFilterType>
      <includeBranchesSpec></includeBranchesSpec>
      <excludeBranchesSpec></excludeBranchesSpec>
      <secretToken>__WEBHOOK_TOKEN__</secretToken>
      <triggerOnNoteRequest>false</triggerOnNoteRequest>
    </com.dabsquared.gitlabjenkins.GitLabPushTrigger>
  </triggers>
  <disabled>false</disabled>
</flow-definition>
XML

# token 用 python 做转义替换，避免 XML 特殊字符与 sed 定界符问题
python3 - "$GITLAB_WEBHOOK_TOKEN" <<'PY'
import sys, pathlib
tok = sys.argv[1].replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')
p = pathlib.Path('/tmp/job.xml')
p.write_text(p.read_text().replace('__WEBHOOK_TOKEN__', tok), encoding='utf-8')
PY

code=$(curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" -H 'Content-Type: application/xml' \
  --data-binary @/tmp/job.xml -o /tmp/create.txt -w '%{http_code}' "$J/createItem?name=maven-demo-pipeline")
echo "createItem=$code"
head -c 200 /tmp/create.txt; echo

if [ "$code" != "200" ]; then
  echo "=== 已存在则更新 config.xml ==="
  curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" -H 'Content-Type: application/xml' \
    --data-binary @/tmp/job.xml -o /dev/null -w 'update=%{http_code}\n' "$J/job/maven-demo-pipeline/config.xml"
fi

echo "=== 触发 #1 ==="
curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $CRUMB" -o /dev/null -w 'build=%{http_code}\n' -X POST "$J/job/maven-demo-pipeline/build"
sleep 12
curl -s -u "$AU" "$J/job/maven-demo-pipeline/lastBuild/api/json?tree=number,building,result,duration" ; echo
