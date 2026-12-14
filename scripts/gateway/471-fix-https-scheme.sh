#!/usr/bin/env bash
# Harbor 换成域名后：API 走 https + -k；Dockerfile 基础镜像也换成域名
set -uo pipefail
cd /root/jenkins-src/shared-library || exit 1
git reset -q --hard origin/main

# 1) manifest 回读：host 不含端口（=域名）时用 https + -k
python3 - <<'PY'
import re,io
p='vars/buildAndPushImage.groovy'
s=open(p).read()
old="""'http://${host}/v2/${project}/${cfg.appName}/manifests/${cfg.version}'"""
new="""'${scheme}://${host}/v2/${project}/${cfg.appName}/manifests/${cfg.version}'"""
if old in s:
    s=s.replace(old,new)
    s=s.replace("curl -sS -u \"\\$HARBOR_USER", "curl -sSk -u \"\\$HARBOR_USER")
    # 在 sh 之前插入 scheme 定义
    s=s.replace('        sh """\n            CODE=000', '        String scheme = host.contains(\':\') ? \'http\' : \'https\'\n        sh """\n            CODE=000')
open(p,'w').write(s)
    print('buildAndPushImage 已改')
else:
    print('buildAndPushImage 未命中，跳过')
PY

# 2) checkImageScan 的 API 也按同样规则
python3 - <<'PY'
p='vars/checkImageScan.groovy'
s=open(p).read()
if '"http://${host}/api/v2.0' in s:
    s=s.replace('"http://${host}/api/v2.0','"${scheme}://${host}/api/v2.0')
    s=s.replace("String  api      =", "String  scheme   = host.contains(':') ? 'http' : 'https'\n    String  api      =")
    s=s.replace("curl -s -o \\$OUT", "curl -sk -o \\$OUT")
    open(p,'w').write(s)
    print('checkImageScan 已改')
else:
    print('checkImageScan 未命中')
PY

git diff --stat
grep -n "scheme" vars/buildAndPushImage.groovy vars/checkImageScan.groovy | head

echo
echo "=== 2) demo-maven 的 Dockerfile 基础镜像 ==="
cd /root/jenkins-src/demo-maven
git reset -q --hard origin/main
sed -i 's#192.168.200.12:30090/library/eclipse-temurin#harbor.corp.local/library/eclipse-temurin#g' Dockerfile Dockerfile.runtime release/deploy/docker/Dockerfile.runtime
grep -n "^FROM" Dockerfile Dockerfile.runtime
git add -A && git -c user.name=root -c user.email=root@corp.local commit -q -m "fix(image): 基础镜像改用 harbor.corp.local（NodePort 30090 已关）"
git push -q origin HEAD:main && echo "  demo-maven 已推送"