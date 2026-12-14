#!/bin/bash
set -u
export KUBECONFIG=${KUBECONFIG:-/etc/kubernetes/admin.conf}
echo "=== /root/.ci 各凭据 ==="
for f in pat jenkins_pass harbor_admin harbor_robot harbor_scan_robot wh_token; do
  if [ -f /root/.ci/$f ]; then echo "[$f] $(cat /root/.ci/$f)"; fi
done

echo ""
echo "=== Rancher ==="
kubectl -n cattle-system get secret --no-headers 2>/dev/null | awk '{print "secret:", $1}'
echo -n "bootstrapPassword: "
kubectl -n cattle-system get secret rancher-admin-secret -o jsonpath='{.data.password}' 2>/dev/null | base64 -d; echo ""
echo -n "rancherVersion: "
kubectl -n cattle-system get deploy rancher -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null; echo ""

echo ""
echo "=== Keycloak secrets ==="
kubectl -n keycloak get secret --no-headers 2>/dev/null | awk '{print "secret:", $1}'
echo -n "kc-admin-pass: "
kubectl -n keycloak get secret keycloak -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d; echo ""

echo ""
echo "=== OpenProject secrets ==="
kubectl -n openproject get secret --no-headers 2>/dev/null | awk '{print "secret:", $1}'

echo ""
echo "=== Monitoring 相关 ==="
kubectl -n monitoring get secret --no-headers 2>/dev/null | awk '{print "secret:", $1}' | head -10
echo -n "grafana-admin-pass: "
kubectl -n monitoring get secret grafana -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d; echo ""

echo ""
echo "=== 其余产品入口清单（clusterip/ingress）==="
kubectl get ingress -A --no-headers 2>/dev/null | awk '{print $1, $3, $4, $5, $6}' | head -40