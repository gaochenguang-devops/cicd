#!/usr/bin/env bash
# 区分「拉不到」和「不存在」：拉一个存在的镜像应成功，拉一个不存在的应得到 404 而不是连接失败
R="unix:///run/containerd/containerd.sock"
echo "=== A) 明知不存在的仓库（证明请求确实到达 Harbor）==="
crictl -r $R pull 192.168.200.12:30090/library/zz-not-exist-abc:v1 2>&1 | tail -2 | sed 's/^/  /'

echo
echo "=== B) 本地强制清干净后，真下载一个已有镜像 ==="
crictl -r $R rmi 192.168.200.12:30090/library/kaniko-executor:v1.23.2-shell >/dev/null 2>&1
crictl -r $R pull 192.168.200.12:30090/library/kaniko-executor:v1.23.2-shell 2>&1 | tail -3 | sed 's/^/  /'
crictl -r $R images 2>/dev/null | grep kaniko | awk '{print "  ", $1, "  size:", $4}'