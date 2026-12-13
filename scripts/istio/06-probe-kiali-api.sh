#!/usr/bin/env bash
set -uo pipefail
BASE="https://kiali.corp.local"
C="curl -sk --resolve kiali.corp.local:443:192.168.200.210 -u monitoring:__GATEWAY_BASIC_PASS__"

probe() {
  code=$($C -o /tmp/p.json -w "%{http_code}" "$BASE$1")
  echo "--- $1 -> $code"
  head -c 400 /tmp/p.json; echo
}

probe "/api/config"
probe "/api/clusters"
probe "/api/istio/status"
probe "/api/namespaces/test-app"
probe "/api/namespaces/test-app/workloads?clusterName=Kubernetes"
probe "/api/namespaces/graph?namespaces=test-app&graphType=versionedApp&duration=10m&clusterName=Kubernetes"