#!/usr/bin/env bash
# 把 Trivy 漏洞库来源从已关闭的 NodePort 改到 Harbor 域名
set -uo pipefail
kubectl -n harbor get sts harbor-trivy -o yaml > /root/gateway/harbor-trivy.sts.bak.yaml
echo "备份：/root/gateway/harbor-trivy.sts.bak.yaml"

kubectl -n harbor set env sts/harbor-trivy \
  SCANNER_TRIVY_DB_REPOSITORY=harbor.corp.local/trivy/trivy-db \
  SCANNER_TRIVY_JAVA_DB_REPOSITORY=harbor.corp.local/trivy/trivy-java-db \
  SCANNER_TRIVY_INSECURE=true

echo "=== 等新 Pod ==="
kubectl -n harbor rollout status sts/harbor-trivy --timeout=180s

echo "=== 校验 env ==="
kubectl -n harbor get sts harbor-trivy -o jsonpath="{range .spec.template.spec.containers[0].env[*]}{.name}={.value}{\"\n\"}{end}" | grep -i "db_repo\|insecure"

echo "=== 触发一次重新扫描（用已经存在的 1.2.3 镜像）==="
PW=$(kubectl -n harbor get secret harbor-core -o jsonpath='{.data.HARBOR_ADMIN_PASSWORD}' | base64 -d)
curl -sk -u "admin:$PW" -X POST -H 'Content-Type: application/json' \
  "https://harbor.corp.local/api/v2.0/projects/apps/repositories/maven-demo/artifacts/1.2.3-d9285c0ebc02/scan" \
  -o /dev/null -w "  触发扫描=%{http_code}\n"
for i in $(seq 1 24); do
  sleep 10
  ST=$(curl -sk -u "admin:$PW" "https://harbor.corp.local/api/v2.0/projects/apps/repositories/maven-demo/artifacts/1.2.3-d9285c0ebc02?with_scan_overview=true" | grep -o '"scan_status":"[^"]*"' | head -1 | cut -d'"' -f4)
  echo "  [$i] scan_status=$ST"
  [ "$ST" = "Success" ] && break
  [ "$ST" = "Error" ] && break
done