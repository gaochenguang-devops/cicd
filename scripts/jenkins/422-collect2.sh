#!/bin/bash
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
echo "rancher_bootstrap: [$(kubectl -n cattle-system get secret bootstrap-secret -o jsonpath='{.data.bootstrapPassword}' 2>/dev/null | base64 -d)]"
echo "rancher_token: [$(kubectl -n cattle-system get secret bootstrap-secret -o jsonpath='{.data.tid}' 2>/dev/null | base64 -d)]"
echo "kc_admin: [$(kubectl -n keycloak get secret keycloak-admin -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d)]"
echo "kc_db: [$(kubectl -n keycloak get secret keycloak-db -o jsonpath='{.data.postgres-password}' 2>/dev/null | base64 -d)]"
echo "grafana_admin: [$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d)]"
echo ""
echo "openproject-secret keys: $(kubectl -n openproject get secret openproject-secret -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}' 2>/dev/null)"
echo "openproject admin pw: [$(kubectl -n openproject get secret openproject-secret -o jsonpath='{.data.OPENPROJECT_ADMIN_PASSWORD}' 2>/dev/null | base64 -d)]"
echo ""
echo "=== gateway 配置里的 upstream 域名（产品入口清单）==="
ls /etc/nginx/conf.d/ 2>/dev/null | head -40
grep -ho "server_name [^;]*;" /etc/nginx/conf.d/*.conf 2>/dev/null | sed 's/server_name //;s/;//' | tr ' ' '\n' | grep -v '^$' | sort -u | head -40