#!/bin/bash
set -u
D="uid=lead01,ou=people,dc=corp,dc=local"
echo "DN: $D"
for pw in '__LDAP_USER_INIT_PASS__' 'Ldap@2026Init' 'P@ssw0rd' 'Ldap@2026' 'Init@2026' 'Corp@2026Init' 'Ldap@2026Init#'; do
  r=$(ldapwhoami -x -H ldap://127.0.0.1:389 -D "$D" -w "$pw" 2>&1)
  case "$r" in
    dn:*) echo "OK  pw=[$pw]  -> $r" ;;
  esac
done
echo "--- 逐个用户 DN ---"
ldapsearch -x -H ldap://127.0.0.1:389 -D "cn=admin,dc=corp,dc=local" -w '__LDAP_ADMIN_PASS__' -b "ou=people,dc=corp,dc=local" "(uid=*)" uid 2>/dev/null | grep "^uid:" | wc -l
echo "--- 组与成员 ---"
ldapsearch -x -H ldap://127.0.0.1:389 -D "cn=admin,dc=corp,dc=local" -w '__LDAP_ADMIN_PASS__' -b "dc=corp,dc=local" "(cn=platform-admins)" member 2>/dev/null | grep "^member:" | head -5