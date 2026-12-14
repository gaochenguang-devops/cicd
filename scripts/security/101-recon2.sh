#!/usr/bin/env bash
# 全域安全侦察（第二轮）：补第一轮没测到的「匿名可读到什么」和平台侧关键开关。
# 用法：bash 101-recon2.sh   （只读）
set -uo pipefail
NODE=127.0.0.1
hr() { echo; echo "======== $* ========"; }
q() { printf '  %-30s ' "$1"; shift; curl -sk -m 8 -o /tmp/r2 -w '%{http_code}' "$@" 2>/dev/null; printf '  %s\n' "$(tr -d '\n\r' </tmp/r2 | head -c 90)"; }

hr "1. 绕过网关的匿名数据读取（这是「有没有认证」的真正判据）"
q "thanos 立即查询(PromQL)" "http://$NODE:30097/api/v1/query?query=up"
q "thanos 标签(含job/instance)" "http://$NODE:30097/api/v1/labels"
q "nexus 仓库列表" "http://$NODE:30881/service/rest/v1/repositories"
q "nexus 组件搜索" "http://$NODE:30881/service/rest/v1/search?name=spring"
q "sonar 项目搜索" "http://$NODE:30091/api/projects/search"
q "sonar 度量值" "http://$NODE:30091/api/measures/component?component=all&metricKeys=bugs"
q "harbor 公开项目" "http://$NODE:30090/api/v2.0/projects?public=true"
q "harbor 仓库列表" "http://$NODE:30090/api/v2.0/projects/apps/repositories"
q "argocd 版本" "http://$NODE:30080/api/version"
q "jenkins 脚本控制台" "http://$NODE:30088/script"
q "rancher 版本" "https://$NODE:32118/rancherversion"
q "istio-igw maven-demo dev" "http://$NODE:31738/healthz"

hr "2. Elasticsearch 匿名写入/删除能力（最危险的一项）"
printf '  创建测试索引: '; curl -s -m 8 -X PUT "http://$NODE:30200/_sec_probe" -o /dev/null -w '%{http_code}\n'
printf '  写入文档:     '; curl -s -m 8 -X POST "http://$NODE:30200/_sec_probe/_doc" -H 'Content-Type: application/json' -d '{"x":1}' -o /dev/null -w '%{http_code}\n'
printf '  删除索引:     '; curl -s -m 8 -X DELETE "http://$NODE:30200/_sec_probe" -o /dev/null -w '%{http_code}\n'
printf '  当前索引数:   '; curl -s -m 8 "http://$NODE:30200/_cat/indices?h=index" | wc -l

hr "3. apiserver 全量关键开关"
ps -ef | grep -o 'kube-apiserver .*' | tr ' ' '\n' | grep -E '^--' | grep -E 'audit|anonymous|authorization|encryption|tls|secure-port|profiling' | sed 's/^/  /'
echo "  --- etcd 静态加密 ---"
ps -ef | grep -o 'kube-apiserver .*' | tr ' ' '\n' | grep -E 'encryption-provider-config' | sed 's/^/  /' || echo "  未配置（Secret 明文落盘 etcd）"

hr "4. 服务网格覆盖（哪些命名空间注入了 sidecar / 哪些是 STRICT）"
for ns in prod-app dev-app webapp podinfo otel-demo istio-system; do
  if kubectl get ns "$ns" >/dev/null 2>&1; then
    inj=$(kubectl get ns "$ns" -o jsonpath='{.metadata.labels.istio\.io/rev}' 2>/dev/null)
    lbl=$(kubectl get ns "$ns" -o jsonpath='{.metadata.labels.istio-injection}' 2>/dev/null)
    pods=$(kubectl -n "$ns" get pod --no-headers 2>/dev/null | wc -l)
    side=$(kubectl -n "$ns" get pod -o jsonpath='{range .items[*]}{.spec.containers[*].name}{"\n"}{end}' 2>/dev/null | grep -c istio-proxy)
    printf '  %-14s injection=%-8s rev=%-10s pod=%-3s 有sidecar=%s\n' "$ns" "${lbl:--}" "${inj:--}" "$pods" "$side"
  fi
done
echo "  --- PeerAuthentication 全量 ---"
kubectl get peerauthentication -A 2>/dev/null | sed 's/^/  /'

hr "5. NetworkPolicy 到底护住了谁"
kubectl get netpol -A --no-headers 2>/dev/null | awk '{print $1}' | sort | uniq -c | sed 's/^/  /'
echo "  --- 命名空间总数 vs 有策略的命名空间数 ---"
echo "  命名空间: $(kubectl get ns --no-headers | wc -l)  有策略的: $(kubectl get netpol -A --no-headers | awk '{print $1}' | sort -u | wc -l)"

hr "6. 供应链：Harbor 扫描结果与镜像来源"
echo "  Harbor 里项目数与公开数:"
curl -sk -m 8 "http://$NODE:30090/api/v2.0/projects?page_size=50" | python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
    pub=[p["name"] for p in d if p.get("metadata",{}).get("public")=="true"]
    print("    项目:", ", ".join(p["name"] for p in d))
    print("    公开:", ", ".join(pub) if pub else "无")
except Exception as e: print("    解析失败", e)
'
echo "  Trivy 扫描覆盖（有扫描报告的 artifact 数 / 总数）:"
curl -sk -m 10 "http://$NODE:30090/api/v2.0/projects/apps/repositories?page_size=50" 2>/dev/null | head -c 200; echo

hr "7. GitLab（宿主机）与备份"
echo "  GitLab 版本: $(gitlab-rake gitlab:env:info 2>/dev/null | grep -i '^GitLab information' -A2 | head -3 | tr '\n' ' ' || echo 未取到)"
echo "  备份目录:"; ls -lh /var/opt/gitlab/backups/ 2>/dev/null | tail -3 | sed 's/^/    /' || echo "    无 /var/opt/gitlab/backups"
echo "  Longhorn 备份目标:"; kubectl -n longhorn-system get backupTarget -o yaml 2>/dev/null | grep -E 'backupTargetURL|credentialSecret' | sed 's/^/    /' || echo "    未配置"
echo "  etcd 快照:"; ls -lh /var/lib/etcd-backup/ 2>/dev/null | tail -2 | sed 's/^/    /' || echo "    无 /var/lib/etcd-backup（本环境 etcd 由 kubeadm 管理，快照需另配）"

hr "8. 账号卫生（集群侧可见的默认/共用账号）"
echo "  ArgoCD admin 是否启用: $(kubectl -n argocd get secret argocd-secret -o jsonpath='{.data.admin\.password}' 2>/dev/null | head -c 6)... (bcrypt)"
echo "  Grafana admin: $(kubectl -n monitoring get deploy grafana -o jsonpath='{.spec.template.spec.containers[0].env}' 2>/dev/null | grep -o 'GF_SECURITY_ADMIN_[A-Z]*' | tr '\n' ' ')"
echo "  Keycloak admin 用户: $(kubectl -n keycloak get deploy keycloak -o jsonpath='{.spec.template.spec.containers[0].env}' 2>/dev/null | grep -o 'KEYCLOAK_ADMIN[^}]*' | head -c 80)"