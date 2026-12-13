#!/bin/bash
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
p() { printf "%-26s %s\n" "$1" "$2"; }

KC_PW=$(kubectl -n keycloak get secret keycloak-admin -o jsonpath='{.data.password}' | base64 -d)
p "keycloak_admin_pw" "$KC_PW"
p "keycloak_admin_user" "$(kubectl -n keycloak get secret keycloak-admin -o jsonpath='{.data.username}' | base64 -d)"

p "openproject_admin_pw" "__OPENPROJECT_ADMIN_PASS__"
p "op_basic_apikey" "$(curl -s -o /tmp/o -w '%{http_code}' -u "apikey:__OPENPROJECT_API_TOKEN__" -k https://openproject.corp.local/api/v3/users/me; echo -n ' '; head -c 60 /tmp/o)"
p "op_basic_admin" "$(curl -s -o /tmp/o -w '%{http_code}' -u "admin:__OPENPROJECT_ADMIN_PASS__" -k https://openproject.corp.local/api/v3/users/me; echo -n ' '; grep -o '"login":"[^"]*"' /tmp/o | head -1)"

p "jaeger_30686" "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:30686/ ; echo)"
p "jaeger_api" "$(curl -s -o /dev/null -w '%{http_code}' 'http://127.0.0.1:30686/api/services' ; echo)"

echo "--- longhorn ingress ---"
kubectl -n longhorn-system get ingress nginx -o yaml 2>/dev/null | grep -E "annotations|auth|nginx.ingress" -A3 | head -20

p "longhorn_basic_mon" "$(curl -s -o /dev/null -w '%{http_code}' -u 'monitoring:__GATEWAY_BASIC_PASS__' -H 'Host: longhorn.corp.local' http://192.168.200.201/ ; echo)"
p "longhorn_noauth" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: longhorn.corp.local' http://192.168.200.201/ ; echo)"

echo "--- LDAP 用户 bind 验证 ---"
which ldapwhoami >/dev/null 2>&1 && ldapwhoami -x -H ldap://127.0.0.1:389 -D "uid=gaochenguang,ou=users,dc=corp,dc=local" -w '__LDAP_USER_INIT_PASS__' 2>&1 | head -3 || echo "ldapwhoami 不可用"
echo "--- LDAP 结构 ---"
ldapsearch -x -H ldap://127.0.0.1:389 -D "cn=admin,dc=corp,dc=local" -w '__LDAP_ADMIN_PASS__' -b "dc=corp,dc=local" "(uid=*)" uid 2>/dev/null | grep -E "^uid:" | head -10
echo "--- LDAP 组 ---"
ldapsearch -x -H ldap://127.0.0.1:389 -D "cn=admin,dc=corp,dc=local" -w '__LDAP_ADMIN_PASS__' -b "dc=corp,dc=local" "(objectClass=groupOfNames)" cn 2>/dev/null | grep -E "^cn:" | head -10