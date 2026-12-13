#!/bin/bash
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
p() { printf "%-26s %s\n" "$1" "$2"; }

echo "--- LDAP 用户口令是否可读 ---"
ldapsearch -x -H ldap://127.0.0.1:389 -D "cn=admin,dc=corp,dc=local" -w '__LDAP_ADMIN_PASS__' -b "ou=users,dc=corp,dc=local" "(uid=lead01)" 2>/dev/null | grep -iE "^userPassword|^uid:" | head -3
echo "--- 试 lead01 绑定 ---"
ldapwhoami -x -H ldap://127.0.0.1:389 -D "uid=lead01,ou=users,dc=corp,dc=local" -w '__LDAP_USER_INIT_PASS__' 2>&1 | head -2

echo ""
echo "--- OpenProject 用户列表 ---"
curl -s -u "apikey:__OPENPROJECT_API_TOKEN__" -k \
  "https://openproject.corp.local/api/v3/users?pageSize=20" | grep -o '"login":"[^"]*"' | head -10

echo ""
echo "--- longhorn 入口 ---"
kubectl -n longhorn-system get ingress -o wide 2>/dev/null
kubectl -n longhorn-system get ingress -o jsonpath='{range .items[*]}{.metadata.name}{" annotations="}{.metadata.annotations}{"\n"}{end}' 2>/dev/null | head -5

echo ""
echo "--- Rancher 版本与入口 ---"
kubectl -n cattle-system get ingress -o wide 2>/dev/null | head -5
p "rancher_ver" "$(kubectl -n cattle-system get deploy rancher -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)"
p "rancher_ui" "$(curl -s -o /dev/null -w '%{http_code}' -k https://rancher.corp.local/ ; echo)"

echo ""
echo "--- Jaeger 入口确认 ---"
kubectl get svc -A --no-headers 2>/dev/null | grep -i jaeger | head -5