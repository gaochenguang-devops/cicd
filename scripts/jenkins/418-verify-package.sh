#!/bin/bash
# 用域名 + -k 下载 #77 的制品包，校验 md5 与包内 md5sum.txt
set -u
T=$(cat /root/.ci/pat)
V=1.0.9-c18fa270bb5e
URL="https://gitlab.corp.local/api/v4/projects/4/packages/generic/maven-demo/$V/maven-demo-$V.tar.gz"

rm -rf /tmp/pkgchk; mkdir -p /tmp/pkgchk; cd /tmp/pkgchk
echo "GET $URL"
CODE=$(curl -k -L -s -H "PRIVATE-TOKEN: $T" -o pkg.tar.gz -w '%{http_code}' "$URL")
echo "http=$CODE size=$(stat -c%s pkg.tar.gz) bytes"
echo "md5=$(md5sum pkg.tar.gz | awk '{print $1}')"
echo "sha256=$(sha256sum pkg.tar.gz | awk '{print $1}')"
echo "filecount=$(tar tzf pkg.tar.gz | grep -v '/$' | wc -l)"
echo "--- 目录结构 ---"
tar tzf pkg.tar.gz | sed 's#^[^/]*/##' | awk -F/ 'NF<=2' | sort | head -40
echo "--- manifest.txt ---"
tar xzf pkg.tar.gz
cd maven-demo-$V
head -30 manifest.txt
echo "--- md5sum -c ---"
md5sum -c md5sum.txt 2>&1 | tail -5
echo "--- 关键脚本可执行位 ---"
ls -l scripts/ bin/ 2>/dev/null | head -20