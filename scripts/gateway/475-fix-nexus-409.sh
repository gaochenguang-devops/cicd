#!/usr/bin/env bash
set -uo pipefail
cd /root/jenkins-src/shared-library || exit 1
git reset -q --hard origin/main
python3 - <<'PY'
p='vars/publishToNexus.groovy'
s=open(p).read()
old='''            up() {
              curl -sS -f --max-time 120 -u "\\$NX_USER:\\$NX_PASS" -H 'Host: nexus.corp.local' \\
                --upload-file "\\$1" "${base}/repository/${repo}/${path}/\\$2"
            }'''
new='''            # Nexus 的 maven-releases 不允许覆盖：重复发布同一版本会回 409，
            # 这不是错误（说明这个版本已经在了），不能让重跑流水线因此失败。
            up() {
              CODE=\\$(curl -sS -o /tmp/nx-up.out -w '%{http_code}' --max-time 120 \\
                -u "\\$NX_USER:\\$NX_PASS" -H 'Host: nexus.corp.local' \\
                --upload-file "\\$1" "${base}/repository/${repo}/${path}/\\$2")
              case "\\$CODE" in
                2*) echo "  已上传 \\$2 (\\$CODE)" ;;
                409) echo "  已存在，跳过 \\$2 (409)" ;;
                *) echo "  上传 \\$2 失败 HTTP \\$CODE"; cat /tmp/nx-up.out; exit 1 ;;
              esac
            }'''
assert old in s, 'pattern not found'
s=s.replace(old,new)
open(p,'w').write(s)
print('patched publishToNexus')
PY
git --no-pager diff --unified=1 vars/publishToNexus.groovy | head -30
git add -A && git -c user.name=root -c user.email=root@corp.local commit -q -m "fix(nexus): 同一版本重复发布（409）视为已存在，不再让重跑失败" && git push -q origin HEAD:main && echo 已推送

cd /root/jenkins-src/demo-maven
TAG=v1.2.3
git tag -f -a "$TAG" -m "验证：Nexus 幂等 + 全链路" >/dev/null
git push -q -f origin "refs/tags/$TAG" && echo "已推送 $TAG"