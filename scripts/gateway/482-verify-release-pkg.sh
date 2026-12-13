#!/usr/bin/env bash
# 验收：#84 交付包可下载、结构完整、md5 一致
set -uo pipefail
URL="https://gitlab.corp.local/api/v4/projects/4/packages/generic/maven-demo/1.2.4-d9285c0ebc02/maven-demo-1.2.4-d9285c0ebc02.tar.gz"
TOK=__GITLAB_PAT__
WORK=/tmp/verify84; rm -rf $WORK; mkdir -p $WORK; cd $WORK

echo "=== 1. 匿名下载（模拟无 token）==="
curl -sk -o /dev/null -w "  anon=%{http_code}\n" "$URL"

echo "=== 2. 带 token 下载 ==="
curl -sk -H "PRIVATE-TOKEN: $TOK" -o pkg.tar.gz -w "  http=%{http_code} size=%{size_download}\n" "$URL"
md5sum pkg.tar.gz

echo "=== 3. 解包结构 ==="
tar tzf pkg.tar.gz | sort | sed -n '1,40p'

echo "=== 4. md5sum.txt 自检 ==="
tar xzf pkg.tar.gz
D=$(ls -d */ | head -1); cd "$D"
echo "  根目录=$D"
md5sum -c md5sum.txt 2>&1 | tail -5
echo "=== 5. manifest 摘要 ==="
head -20 manifest.txt

echo "=== 6. 生产环境实际对外响应 ==="
curl -sk -o /dev/null -w "  https://maven-demo.corp.local/healthz=%{http_code}\n" https://maven-demo.corp.local/healthz 2>/dev/null || true
kubectl -n prod-app get deploy maven-demo -o jsonpath='  image={.spec.template.spec.containers[0].image}{"\n"}'
kubectl -n prod-app get pods -l app.kubernetes.io/name=maven-demo -o wide 2>/dev/null | head -4