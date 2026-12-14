#!/usr/bin/env bash
# 用一个临时 Pod 验证：共享库里新用的地址在集群内确实可达
set -uo pipefail
kubectl -n jenkins delete pod lib-url-probe --ignore-not-found >/dev/null 2>&1
cat <<'EOF' | kubectl -n jenkins apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata:
  name: lib-url-probe
  labels: {app: lib-url-probe}
spec:
  restartPolicy: Never
  containers:
    - name: probe
      image: harbor.corp.local/library/busybox:1.36
      command: ["sh","-c"]
      args:
        - |
          echo "--- Sonar (集群内 DNS) ---"
          wget -q -T 5 -O /dev/null "http://sonarqube.sonar.svc.cluster.local:9000/api/system/status" && echo "  200 OK" || echo "  失败"
          echo "--- Artifactory (集群内 DNS) ---"
          wget -q -T 5 -O /dev/null "http://artifactory-router.artifactory.svc.cluster.local:8082/api/system/ping" && echo "  200 OK" || echo "  失败"
          echo "--- Harbor 域名 V2 端点 ---"
          wget -q -T 5 -O /dev/null "https://harbor.corp.local/v2/" && echo "  200 OK" || echo "  失败（自签 CA，Jib 侧 allowInsecureRegistries 会忽略校验）"
EOF
kubectl -n jenkins wait --for=jsonpath='{.status.phase}'=Succeeded pod/lib-url-probe --timeout=90s >/dev/null 2>&1
kubectl -n jenkins logs lib-url-probe 2>&1
kubectl -n jenkins delete pod lib-url-probe --wait=false >/dev/null 2>&1