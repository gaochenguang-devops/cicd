#!/bin/bash
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}

echo "=== longhorn basic-auth ==="
echo -n "secret keys: "; kubectl -n longhorn-system get secret basic-auth -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}' 2>/dev/null; echo ""
echo -n "usernames: "; kubectl -n longhorn-system get secret basic-auth -o jsonpath='{.data.auth}' 2>/dev/null | base64 -d | cut -d: -f1 | tr '\n' ' '; echo ""

echo ""
echo "=== LDAP 实际 DN ==="
ldapsearch -x -H ldap://127.0.0.1:389 -D "cn=admin,dc=corp,dc=local" -w '__LDAP_ADMIN_PASS__' -b "dc=corp,dc=local" "(uid=lead01)" dn 2>/dev/null | grep -E "^dn:"
echo -n "属性列表: "
ldapsearch -x -H ldap://127.0.0.1:389 -D "cn=admin,dc=corp,dc=local" -w '__LDAP_ADMIN_PASS__' -b "dc=corp,dc=local" "(uid=lead01)" dn 2>/dev/null | head -2 >/dev/null
ldapsearch -x -H ldap://127.0.0.1:389 -D "cn=admin,dc=corp,dc=local" -w '__LDAP_ADMIN_PASS__' -b "dc=corp,dc=local" "(uid=lead01)" "*" 2>/dev/null | grep -oE "^[a-zA-Z]+:" | sort -u | tr '\n' ' '
echo ""
echo "=== 尝试常见初始口令 ==="
for pw in '__LDAP_USER_INIT_PASS__' 'Ldap@2026Init' 'P@ssw0rd' 'Ldap@2026' 'Init@2026'; do
  if ldapwhoami -x -H ldap://127.0.0.1:389 -D "uid=lead01,ou=users,dc=corp,dc=local" -w "$pw" >/dev/null 2>&1; then echo "OK: $pw"; fi
done
echo "(无输出=都没通过)"

echo ""
echo "=== OpenProject admin 试探 ==="
for u in admin administrator; do
  c=$(curl -s -o /tmp/o -w '%{http_code}' -u "$u:__OPENPROJECT_ADMIN_PASS__" -k https://openproject.corp.local/api/v3/users/me)
  echo "$u -> $c"
done
echo -n "openproject apikey user roles: "
curl -s -u "apikey:__OPENPROJECT_API_TOKEN__" -k https://openproject.corp.local/api/v3/users/6 | grep -o '"admin":[a-z]*' | head -1