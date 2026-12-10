#!/bin/bash
# 把 JCasC 里 agent 的 jnlp 镜像切到 -helm 版，reload 生效，并清掉复用的旧 pod
#
# 三个容易漏的点：
#   1. ConfigMap 改了不等于 Jenkins 改了 —— JCasC 只在 reload 时读文件
#   2. reload 成功也不等于下次构建就用新镜像 —— Kubernetes 插件会把空闲 pod
#      留着复用（idleMinutes），必须显式删掉，否则还是旧镜像，报 helm: not found
#   3. 替换必须断言"只匹配到 1 处"，否则静默改错文件也看不出来
#
# 用法：python scripts/tools/ssh_exec.py --script scripts/jenkins/396-switch-agent-image.sh
set -uo pipefail

J='http://192.168.200.12:30088'
AU='breakglass:__JENKINS_BREAKGLASS_PASS__'
OLD='jenkins-agent:jdk21-maven-kubectl'
NEW='jenkins-agent:jdk21-maven-kubectl-helm'

echo "=== 1. 精确替换 ConfigMap 里的镜像 tag ==="
kubectl -n jenkins get cm jenkins-casc -o json > /tmp/casc-before.json
python3 - <<'PY'
import json
p = "/tmp/casc-before.json"
d = json.load(open(p))
key = "10-core.yaml"
body = d["data"][key]
old, new = "jenkins-agent:jdk21-maven-kubectl\"", "jenkins-agent:jdk21-maven-kubectl-helm\""
n = body.count(old)
print("  匹配 %d 处" % n)
assert n == 1, "匹配数不为 1，中止（避免改错）"
d["data"][key] = body.replace(old, new)
json.dump({"data": {key: d["data"][key]}}, open("/tmp/casc-patch.json", "w"), ensure_ascii=False)
print("  已生成 patch")
PY

if [ $? -ne 0 ]; then echo "  替换失败，退出"; exit 1; fi

kubectl -n jenkins patch cm jenkins-casc --type merge --patch-file /tmp/casc-patch.json
kubectl -n jenkins get cm jenkins-casc -o jsonpath='{.data.10-core\.yaml}' | grep -n 'jenkins-agent' | sed 's/^/  /'

echo
echo "=== 2. reload JCasC ==="
CK=/tmp/casc-ck; rm -f $CK
C=$(curl -s -c $CK -u "$AU" "$J/crumbIssuer/api/json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["crumb"])')
curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $C" -o /dev/null -w '  reload http=%{http_code}\n' \
  -X POST "$J/configuration-as-code/reload"

echo
echo "=== 3. 从 Jenkins 运行时读 podTemplate（这才是真正生效的配置） ==="
curl -s -b $CK -u "$AU" -H "Jenkins-Crumb: $C" -X POST "$J/scriptText" \
  --data-urlencode 'script=println Jenkins.instance.clouds.collect{ it.name + " => " + it.templates.collect{ t -> t.name + ": " + t.containers.collect{ c -> c.name + "=" + c.image }.join(", ") }.join(" | ") }.join("\n")'

echo
echo "=== 4. 删掉复用的空闲 agent pod（不删就会继续用旧镜像） ==="
for p in $(kubectl -n jenkins get pods -o name 2>/dev/null | grep -E 'pods?/maven-' | sed 's|pod/||'); do
  echo "  删除 $p"
  kubectl -n jenkins delete pod "$p" --wait=false --grace-period=0 --force >/dev/null 2>&1
done
sleep 5
kubectl -n jenkins get pods -o custom-columns='NAME:.metadata.name,PHASE:.status.phase' | grep -E 'maven|NAME' || echo "  已无残留 agent pod"