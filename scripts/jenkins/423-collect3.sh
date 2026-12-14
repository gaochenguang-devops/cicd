#!/bin/bash
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
echo "=== 缺失项采集 ==="
echo "keycloak-admin keys: $(kubectl -n keycloak get secret keycloak-admin -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}' 2>/dev/null)"
echo "kc admin pw: [$(kubectl -n keycloak get secret keycloak-admin -o jsonpath='{.data.admin_password}' 2>/dev/null | base64 -d)]"
echo "openproject admin pw: [$(kubectl -n openproject get secret openproject-secret -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d)]"
echo "openproject db pw: [$(kubectl -n openproject get secret openproject-secret -o jsonpath='{.data.db-password}' 2>/dev/null | base64 -d)]"
echo "harbor db pw: [$(kubectl -n harbor get secret harbor-db -o jsonpath='{.data.password}' 2>/dev/null | base64 -d)]"
echo "harbor admin pw(k8s): [$(kubectl -n harbor get secret harbor-core -o jsonpath='{.data.HARBOR_ADMIN_PASSWORD}' 2>/dev/null | base64 -d)]"
echo ""
echo "=== DNS ==="
for h in gitlab.corp.local jenkins.corp.local harbor.corp.local sonar.corp.local artifactory.corp.local argocd.corp.local grafana.corp.local prometheus.corp.local alertmanager.corp.local keycloak.corp.local nexus.corp.local rancher.corp.local openproject.corp.local jaeger.corp.local longhorn.corp.local; do
  printf "%-26s %s\n" "$h" "$(getent hosts $h 2>/dev/null | awk '{print $1}' | head -1)"
done