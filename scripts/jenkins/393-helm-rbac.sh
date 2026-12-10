#!/bin/bash
# 给 CI 的 ci-deployer 角色补上 Helm 需要的权限
#
# 为什么必须补：
#   Helm 3 把每个 release 的元数据存在同命名空间的 Secret 里
#   （sh.helm.release.v1.<release>.v<rev>），没 secrets 权限时 helm upgrade 会
#   在"保存 release"这一步报 forbidden，前面的资源明明已经渲染成功了。
#   --atomic 回滚还会 delete 掉本次升级新建的资源，所以 verbs 里要有 delete。
#
# 用法：python scripts/tools/ssh_exec.py --script scripts/jenkins/393-helm-rbac.sh
set -uo pipefail

echo "=== 应用 Role（三个环境命名空间） ==="
for ns in dev-app test-app prod-app; do
  kubectl apply -f - <<YAML
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: ci-deployer
  namespace: ${ns}
rules:
  - apiGroups: ["apps"]
    resources: ["deployments", "replicasets", "statefulsets"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: [""]
    resources: ["services", "configmaps", "secrets"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  - apiGroups: [""]
    resources: ["pods", "pods/log", "events"]
    verbs: ["get", "list", "watch"]
YAML
done

echo
echo "=== 权限自检（以 jenkins-deployer 身份） ==="
SA='system:serviceaccount:jenkins:jenkins-deployer'
for ns in dev-app test-app prod-app; do
  for res in secrets deployments services pods; do
    for verb in create delete get; do
      r=$(kubectl auth can-i "$verb" "$res" -n "$ns" --as="$SA" 2>/dev/null)
      printf "  %-9s %-12s %-7s %s\n" "$ns" "$res" "$verb" "$r"
    done
  done
done

echo
echo "=== Helm 存 release 用的 Secret 前缀核对 ==="
for ns in dev-app test-app prod-app; do
  echo -n "  $ns: "
  kubectl -n "$ns" get secret -o name 2>/dev/null | grep -c 'helm.release' || echo 0
done