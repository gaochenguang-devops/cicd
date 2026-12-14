#!/usr/bin/env bash
set -o pipefail
echo "=== 真实网络拉取测试：用未缓存过的镜像（alpine:3.20）推入 Harbor，再按老名字拉 ==="
PW=$(kubectl -n harbor get secret harbor-core -o jsonpath="{.data.HARBOR_ADMIN_PASSWORD}" | base64 -d)
podman pull -q docker.m.daocloud.io/library/alpine:3.20 2>&1 | tail -1
podman tag docker.m.daocloud.io/library/alpine:3.20 harbor.corp.local/library/zz-np-net:v1 >/dev/null 2>&1
podman push -q harbor.corp.local/library/zz-np-net:v1 --tls-verify=true 2>&1 | tail -1
echo "--- containerd 按 192.168.200.12:30090 拉（NodePort 已关闭）---"
crictl -r unix:///run/containerd/containerd.sock pull 192.168.200.12:30090/library/zz-np-net:v1 2>&1 | tail -2
echo "--- 校验本地镜像 ---"
crictl -r unix:///run/containerd/containerd.sock images 2>/dev/null | grep zz-np-net | awk '{print "  ", $1, $3}'
echo "--- 清理 ---"
curl -sk -u "admin:$PW" -X DELETE "https://harbor.corp.local/api/v2.0/projects/library/repositories/zz-np-net" -o /dev/null -w "  Harbor 删除=%{http_code}\n"
crictl -r unix:///run/containerd/containerd.sock rmi 192.168.200.12:30090/library/zz-np-net:v1 >/dev/null 2>&1
podman rmi -f harbor.corp.local/library/zz-np-net:v1 >/dev/null 2>&1

echo
echo "=== 基线第 18 行（longhorn）单测 ==="
printf "  无凭据: %s\n" "$(curl -sk -o /dev/null -w '%{http_code}' --resolve longhorn.corp.local:443:192.168.200.210 https://longhorn.corp.local/)"
UP=$(kubectl -n gateway get secret gateway-basic-auth -o jsonpath='{.data.htpasswd}' | base64 -d | cut -d: -f1 | head -1)
echo "  用户存在: ${UP:-（无）}"