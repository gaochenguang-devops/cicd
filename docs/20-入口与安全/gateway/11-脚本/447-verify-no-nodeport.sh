#!/usr/bin/env bash
set -o pipefail
echo "=== 1) 18 站回归（按基线）==="
while IFS=$'\t' read -r h exp note; do
  case "$h" in ""|'#'*) continue ;; esac
  c=$(curl -sk -o /dev/null -w "%{http_code}" --max-time 8 --resolve "$h.corp.local:443:192.168.200.210" "https://$h.corp.local/")
  if echo ",$exp," | grep -q ",$c,"; then printf "  %-13s %s OK\n" "$h" "$c"; else printf "  %-13s %s 期望 %s 失败\n" "$h" "$c" "$exp"; fi
done < /root/gateway/expected-status.tsv

echo
echo "=== 2) 老 NodePort 端口应全部关闭 ==="
for p in 30090 30088 30087 30091 30686 32118 30200 30081 30881 30097; do
  if timeout 3 bash -c "echo > /dev/tcp/192.168.200.12/$p" 2>/dev/null; then echo "  $p 仍可连（异常）"; else echo "  $p 已关闭 OK"; fi
done

echo
echo "=== 3) 用老镜像名 192.168.200.12:30090/... 拉取（NodePort 已关，验证 containerd 别名）==="
PW=$(kubectl -n harbor get secret harbor-core -o jsonpath="{.data.HARBOR_ADMIN_PASSWORD}" | base64 -d)
podman tag docker.m.daocloud.io/library/busybox:1.36 harbor.corp.local/library/zz-np-test:v1 >/dev/null 2>&1
podman push -q harbor.corp.local/library/zz-np-test:v1 --tls-verify=true 2>&1 | tail -1
crictl -r unix:///run/containerd/containerd.sock pull 192.168.200.12:30090/library/zz-np-test:v1 2>&1 | tail -2
curl -sk -u "admin:$PW" -X DELETE "https://harbor.corp.local/api/v2.0/projects/library/repositories/zz-np-test" -o /dev/null -w "  清理 Harbor 镜像=%{http_code}\n"
crictl -r unix:///run/containerd/containerd.sock rmi 192.168.200.12:30090/library/zz-np-test:v1 >/dev/null 2>&1
podman rmi -f harbor.corp.local/library/zz-np-test:v1 >/dev/null 2>&1
echo "  本地清理完成"

echo
echo "=== 4) 服务类型总览 ==="
kubectl get svc -A --no-headers -o custom-columns="NS:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.type,NP:.spec.ports[*].nodePort" | awk '$3=="NodePort"{print "  NodePort 残留:",$1"/"$2; n++} END{if(!n) print "  已无 NodePort 类型服务"}'
kubectl get svc -A --no-headers -o custom-columns="TYPE:.spec.type" | sort | uniq -c