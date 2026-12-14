#!/usr/bin/env bash
# 全域安全侦察：一次性收集「谁能进来 / 进来后能碰到什么」的客观事实。
# 用法：bash 100-recon.sh   （在 K8s 节点上执行，只读，不改任何东西）
# 输出：六段——暴露面探活、认证矩阵、Secret 形态、网格与审计、Pod 危险配置、镜像卫生
set -uo pipefail
NODE=127.0.0.1

hr() { echo; echo "======== $* ========"; }

# 打印一行：名称 / HTTP码 / 响应前 60 字（判断是否匿名可读）
probe() {
  local name=$1 url=$2
  local code body
  body=$(curl -sk -m 6 "$url" 2>/dev/null | tr -d '\n' | head -c 60)
  code=$(curl -sk -m 6 -o /dev/null -w '%{http_code}' "$url" 2>/dev/null)
  printf '  %-26s %-4s %s\n' "$name" "$code" "$body"
}

hr "1. 节点直连探活（绕过统一网关，看哪些口无认证/默认口令可回数据）"
echo "  （200/401/403 含义不同：200+数据=匿名可读，401/403=有认证挡住，000=不通）"
probe "argocd 30080"        "http://$NODE:30080/api/v1/settings"
probe "keycloak 30087"      "http://$NODE:30087/realms/corp/.well-known/openid-configuration"
probe "jenkins 30088"       "http://$NODE:30088/api/json"
probe "harbor 30090"        "http://$NODE:30090/api/v2.0/systeminfo"
probe "sonar 30091"         "http://$NODE:30091/api/system/status"
probe "artifactory 30092"   "http://$NODE:30092/artifactory/api/system/ping"
probe "thanos 30097"        "http://$NODE:30097/-/ready"
probe "nexus 30881"         "http://$NODE:30881/service/rest/v1/status"
probe "elasticsearch 30200" "http://$NODE:30200/_cat/indices?h=index&format=json"
probe "jaeger 30686"        "http://$NODE:30686/api/services"
probe "rancher 32118"       "https://$NODE:32118/ping"
probe "otel-demo 30081"     "http://$NODE:30081/"
probe "istio-igw 31738"     "http://$NODE:31738/"
probe "ingress-nginx 30780" "http://$NODE:30780/"

hr "2. 匿名可达的控制台（Harbor/ArgoCD/Sonar 等项目列表是否裸奔）"
echo "  harbor 项目列表:"; curl -sk -m 6 "http://$NODE:30090/api/v2.0/projects?page_size=3" | head -c 200; echo
echo "  sonar 用户列表:"; curl -sk -m 6 "http://$NODE:30091/api/users/search" | head -c 200; echo
echo "  argocd 应用列表:"; curl -sk -m 6 "http://$NODE:30080/api/v1/applications" | head -c 120; echo

hr "3. Secret 形态（Opaque=普通键值，多数是明文口令；看有没有放到 git 里）"
kubectl get secret -A --no-headers -o custom-columns='NS:.metadata.namespace,TYPE:.type' \
  | awk '{c[$2]++} END{for(t in c) printf "  %-32s %s\n", t, c[t]}' | sort -k1
echo "  —— 总 Secret 数：$(kubectl get secret -A --no-headers | wc -l)"

hr "4. 服务网格与审计"
echo "  PeerAuthentication:"; kubectl get peerauthentication -A --no-headers 2>/dev/null | sed 's/^/    /' || echo "    无"
echo "  prod-app Namespace 注入标签: $(kubectl get ns prod-app -o jsonpath='{.metadata.labels}' 2>/dev/null)"
echo "  apiserver 审计相关参数:"
ps -ef 2>/dev/null | grep -o 'kube-apiserver.*' | tr ' ' '\n' | grep -E '^--(audit|authorization-mode|enable-admission|anonymous-auth)' | sed 's/^/    /' || echo "    未取到"
echo "  kubelet 10250 健康检查（401/403=需认证，200=裸奔）:"
curl -sk -m 5 -o /dev/null -w "    code=%{http_code}\n" https://127.0.0.1:10250/healthz
echo "  etcd：" "$(kubectl get ns --no-headers | grep -c etcd) 个 etcd 命名空间"
ps -ef 2>/dev/null | grep -o 'etcd.*' | tr ' ' '\n' | grep -E '^--(client-cert-auth|listen-client-urls|peer-client-cert-auth)' | sed 's/^/    /' || true

hr "5. Pod 危险配置统计（privileged / hostNetwork / hostPID / hostPath）"
echo "  privileged:  $(kubectl get pod -A -o json | python3 -c 'import json,sys;d=json.load(sys.stdin);print(sum(1 for p in d["items"] for c in p["spec"].get("containers",[]) if c.get("securityContext",{}).get("privileged")))')"
echo "  hostNetwork: $(kubectl get pod -A -o json | python3 -c 'import json,sys;d=json.load(sys.stdin);print(sum(1 for p in d["items"] if p["spec"].get("hostNetwork")))')"
echo "  hostPID:     $(kubectl get pod -A -o json | python3 -c 'import json,sys;d=json.load(sys.stdin);print(sum(1 for p in d["items"] if p["spec"].get("hostPID")))')"
echo "  hostPath 卷: $(kubectl get pod -A -o json | python3 -c 'import json,sys;d=json.load(sys.stdin);print(sum(1 for p in d["items"] for v in p["spec"].get("volumes",[]) if "hostPath" in v))')"
echo "  无 limits 的容器: $(kubectl get pod -A -o json | python3 -c 'import json,sys;d=json.load(sys.stdin);n=0
for p in d["items"]:
  if p["metadata"].get("namespace")=="kube-system": continue
  for c in p["spec"].get("containers",[]):
    if not c.get("resources",{}).get("limits"): n+=1
print(n)')"

hr "6. 镜像卫生（用 latest / 无 tag / docker.io 直连）"
kubectl get pod -A -o json | python3 -c '
import json,sys
d=json.load(sys.stdin)
latest=[];dockerhub=[];notls=[]
for p in d["items"]:
    for c in p["spec"].get("containers",[])+p["spec"].get("initContainers",[]):
        i=c["image"]
        if i.endswith(":latest") or (":" not in i.split("/")[-1]): latest.append(i)
        if i.startswith(("docker.io","index.docker.io")) or ("/" not in i.split(":")[0]): dockerhub.append(i)
print("  latest/无 tag: "+str(len(latest)))
for i in sorted(set(latest))[:8]: print("    - "+i)
print("  走 docker.io 直连: "+str(len(dockerhub)))
'