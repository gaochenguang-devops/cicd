#!/bin/bash
# 校验 #77：无自触发 tag / ⑨ 确认痕迹 / Harbor 镜像
set -u
J=http://192.168.200.12:30088
AU="breakglass:$(cat /root/.ci/jenkins_pass)"
T=$(cat /root/.ci/pat)

echo "=== 1. ⑨ 制品确认阶段日志 ==="
curl -s -u "$AU" "$J/job/maven-demo-pipeline/77/consoleText" > /tmp/b77.log
grep -n -A2 -B2 "制品确认\|等待人工\|确认：生成并上传" /tmp/b77.log | head -40
echo ""
echo "--- ⑦ 审批行 ---"
grep -n "productionApproval\|artifactApproval" /tmp/b77.log | head -10

echo ""
echo "=== 2. GitLab tags（看有没有自触发 tag） ==="
curl -s --header "PRIVATE-TOKEN: $T" "http://192.168.200.12/api/v4/projects/4/repository/tags?per_page=20" \
  | grep -o '"name":"[^"]*"' | head -20

echo ""
echo "=== 3. Release 列表 ==="
curl -s --header "PRIVATE-TOKEN: $T" "http://192.168.200.12/api/v4/projects/4/releases?per_page=5" \
  | grep -o '"tag_name":"[^"]*"' | head -10

echo ""
echo "=== 4. 包仓库里的制品 ==="
curl -s --header "PRIVATE-TOKEN: $T" "http://192.168.200.12/api/v4/projects/4/packages?per_page=10&order_by=created_at&sort=desc" \
  | grep -o '"name":"[^"]*","version":"[^"]*"' | head -5

echo ""
echo "=== 5. Harbor 镜像 ==="
curl -s -u "robot\$$(cat /root/.ci/harbor_robot | cut -d: -f1):$(cat /root/.ci/harbor_robot | cut -d: -f2)" \
  -H "Accept: application/json" \
  "http://192.168.200.12:30090/api/v2.0/projects/apps/repositories/maven-demo/artifacts?page_size=5&with_tag=true&with_scan_overview=true" \
  | grep -o '"name":"1\.0\.9[^"]*"\|"Critical":[0-9]*\|"High":[0-9]*' | head -10