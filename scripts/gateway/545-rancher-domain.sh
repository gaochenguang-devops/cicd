#!/usr/bin/env bash
# 545-rancher-domain.sh —— 把 Rancher 从 IP:32118 切成 https://rancher.corp.local（走 gateway nginx）
#
# 用法: 545-rancher-domain.sh <apply|verify|rollback>
#
# 为什么必须三步走（每步的坑都是实际踩出来的）：
#   1) ConfigMap 用 subPath 挂进容器，subPath 挂载永不热更新 —— kubectl apply 完
#      Pod 内文件还是旧字节数，nginx -s reload 也只是把旧配置再加载一遍。必须
#      rollout restart 重建 Pod。
#   2) Rancher 的 server-url 改不了：PUT/PATCH /v3/settings/server-url 都返回
#      MethodNotAllow（这是被 Rancher 保护的只读 setting）。唯一改法是 patch
#      Deployment 的 CATTLE_SERVER_URL env —— env 优先级高于 CRD 里的值。
#   3) ui-dashboard-index 必须跟着换成域名。否则从域名打开页面后，Dashboard 静态包
#      仍从 IP:32118 加载，前端算出的 API base 打到旧 origin，登录后一片空白。
set -u

RANCHER_HOST="${RANCHER_HOST:-rancher.corp.local}"
VIP="${VIP:-192.168.200.210}"
NS="${NS:-cattle-system}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASS="${ADMIN_PASS:-__RANCHER_ADMIN_PASS__}"
DASHBOARD_PATH="/assets/local-dashboard/ui.html"
RESOLVE="--resolve ${RANCHER_HOST}:443:${VIP}"

hr() { echo "------------------------------------------------------------"; }

login() {
  curl -sk -X POST $RESOLVE \
    "https://${RANCHER_HOST}/v3-public/localProviders/local?action=login" \
    -H 'Content-Type: application/json' \
    -d "{\"username\":\"${ADMIN_USER}\",\"password\":\"${ADMIN_PASS}\",\"responseType\":\"json\"}" \
    --max-time 40 \
    | python3 -c 'import sys,json;print(json.load(sys.stdin).get("token",""))'
}

do_apply() {
  hr; echo "[1/6] 更新网关 ConfigMap（若尚未插入）"
  python3 "$(dirname "$0")/544-add-rancher-vhost.py" || exit 1

  if [ -s /tmp/nginx.conf.new ]; then
    hr; echo "[2/6] 语法预检"
    POD=$(kubectl -n gateway get pods -l app=gateway -o jsonpath='{.items[0].metadata.name}')
    kubectl -n gateway cp /tmp/nginx.conf.new "$POD:/tmp/nginx.conf.new" >/dev/null 2>&1
    kubectl -n gateway exec "$POD" -- nginx -t -c /tmp/nginx.conf.new 2>&1 | sed 's/^/  /'

    echo "  写入 ConfigMap..."
    kubectl -n gateway create cm gateway-nginx-conf \
      --from-file=nginx.conf=/tmp/nginx.conf.new \
      --dry-run=client -o yaml | kubectl apply -f - 2>&1 | sed 's/^/  /'

    hr; echo "[3/6] 重建网关 Pod（subPath 不热更新，只能重建）"
    kubectl -n gateway rollout restart deploy/gateway >/dev/null 2>&1
    kubectl -n gateway rollout status deploy/gateway --timeout=180s 2>&1 | sed 's/^/  /'
  else
    hr; echo "[2-3/6] ConfigMap 无需改动，跳过重建"
  fi

  hr; echo "[4/6] 网关侧反代自检"
  for p in / /healthz "$DASHBOARD_PATH"; do
    printf "  %-40s -> %s\n" "$p" \
      "$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 $RESOLVE "https://${RANCHER_HOST}${p}")"
  done

  hr; echo "[5/6] 改 Rancher 的 server-url（只能 patch Deployment env）"
  kubectl -n "$NS" patch deploy rancher --type=strategic -p "{
    \"spec\":{\"template\":{\"spec\":{\"containers\":[
      {\"name\":\"rancher\",\"env\":[{\"name\":\"CATTLE_SERVER_URL\",\"value\":\"https://${RANCHER_HOST}\"}]}
    ]}}}
  }" 2>&1 | sed 's/^/  /'
  kubectl -n "$NS" rollout status deploy/rancher --timeout=300s 2>&1 | sed 's/^/  /'

  hr; echo "[6/6] 改 ui-dashboard-index 为域名"
  TOKEN=$(login)
  if [ ${#TOKEN} -lt 20 ]; then
    echo "  登录失败（token 长度 ${#TOKEN}），跳过 dashboard-index 修改"
  else
    curl -sk -X PUT $RESOLVE \
      -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
      "https://${RANCHER_HOST}/v3/settings/ui-dashboard-index" \
      -d "{\"value\":\"https://${RANCHER_HOST}${DASHBOARD_PATH}\"}" --max-time 25 \
      | python3 -c 'import sys,json;d=json.load(sys.stdin);print("  ->",d.get("value"),"| code:",d.get("code"))'
  fi

  do_verify
}

do_verify() {
  hr; echo "== 网关 =="
  kubectl -n gateway get pods -l app=gateway -o wide --no-headers 2>/dev/null | sed 's/^/  /'
  kubectl -n gateway get cm gateway-nginx-conf -o jsonpath='{.data.nginx\.conf}' 2>/dev/null \
    | grep -c "server_name " | sed 's/^/  server 块总数: /'

  hr; echo "== Rancher 设置 =="
  TOKEN=$(login)
  if [ ${#TOKEN} -lt 20 ]; then
    echo "  登录失败"
  else
    for s in server-version server-url ui-dashboard-index; do
      printf "  %-20s = %s\n" "$s" \
        "$(curl -sk -H "Authorization: Bearer $TOKEN" $RESOLVE "https://${RANCHER_HOST}/v3/settings/$s" \
           | python3 -c 'import sys,json;print(json.load(sys.stdin).get("value"))' 2>/dev/null)"
    done
    printf "  %-20s = %s\n" "admin locale" \
      "$(curl -sk -H "Authorization: Bearer $TOKEN" $RESOLVE "https://${RANCHER_HOST}/v1/userpreferences/user-4ldtv" \
         | python3 -c 'import sys,json;print(json.load(sys.stdin).get("data"))' 2>/dev/null)"
    echo "  CATTLE_SERVER_URL(env) =" \
      "$(kubectl -n "$NS" get deploy rancher -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="CATTLE_SERVER_URL")].value}')"
  fi

  hr; echo "== 关键路径 =="
  for p in / /assets/local-dashboard/ui.html /assets/local-dashboard/js/index.722aab92.js /translations/zh-hans.json /v3-public/localProviders/local; do
    printf "  %-50s -> %s\n" "$p" \
      "$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 $RESOLVE "https://${RANCHER_HOST}${p}")"
  done

  hr; echo "== 全站域名回归 =="
  for h in rancher gitlab jenkins harbor sonar artifactory argocd keycloak ldapadmin prometheus alertmanager thanos grafana openproject nexus; do
    printf "  %-18s -> %s\n" "${h}.corp.local" \
      "$(curl -sk -o /dev/null -w '%{http_code}' --max-time 15 --resolve "${h}.corp.local:443:${VIP}" "https://${h}.corp.local/")"
  done

  hr; echo "== 期望 =="
  echo "  rancher.corp.local/          200"
  echo "  ui.html                      200（Dashboard 本地化包）"
  echo "  zh-hans.json                 200（汉化语言包）"
  echo "  server-url                   https://${RANCHER_HOST}"
  echo "  admin locale                 {'locale': 'zh-hans'}"
  echo "  其它站点                     200/302/401/403 均正常（不是 502/421）"
}

do_rollback() {
  hr; echo "回滚 1：CATTLE_SERVER_URL 改回 IP:32118"
  kubectl -n "$NS" patch deploy rancher --type=strategic -p '{
    "spec":{"template":{"spec":{"containers":[
      {"name":"rancher","env":[{"name":"CATTLE_SERVER_URL","value":"https://192.168.200.12:32118"}]}
    ]}}}
  }' 2>&1 | sed 's/^/  /'
  kubectl -n "$NS" rollout status deploy/rancher --timeout=300s 2>&1 | sed 's/^/  /'

  hr; echo "回滚 2：ui-dashboard-index 改回 IP:32118"
  TOKEN=$(login)
  [ ${#TOKEN} -ge 20 ] && curl -sk -X PUT $RESOLVE \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    "https://${RANCHER_HOST}/v3/settings/ui-dashboard-index" \
    -d '{"value":"https://192.168.200.12:32118/assets/local-dashboard/ui.html"}' --max-time 25 \
    | python3 -c 'import sys,json;d=json.load(sys.stdin);print("  ->",d.get("value"))'

  hr; echo "回滚 3：网关配置需手动恢复"
  echo "  kubectl apply -f /root/gateway-backup-*/nginx-conf.yaml"
  echo "  kubectl -n gateway rollout restart deploy/gateway"
  echo "  （备份目录：ls -d /root/gateway-backup-*）"
}

case "${1:-}" in
  apply)    do_apply ;;
  verify)   do_verify ;;
  rollback) do_rollback ;;
  *) echo "用法: $0 <apply|verify|rollback>"; exit 2 ;;
esac