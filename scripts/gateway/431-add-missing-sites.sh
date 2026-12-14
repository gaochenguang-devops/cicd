#!/usr/bin/env bash
# ============================================================================
# 431-add-missing-sites.sh —— 给 gateway 补回缺失的 server 段
#
# 背景：gateway-nginx-conf 里只有 15 个站点，缺 jaeger / rancher / openproject /
#       nexus 四个域名。这四个 Host 落到 default_server，被 `return 421` 拒掉，
#       浏览器表现就是 ERR_INVALID_RESPONSE（不是 502，也不是连接被拒）。
#
# 做法：读现有 ConfigMap → 在 default_server 之前插入 4 个 server 段 → apply →
#       rollout restart → 逐域名回归测试。
# 幂等：已经存在的 server_name 会跳过，重复执行不会产生重复段。
# ============================================================================
set -uo pipefail
NS=gateway
CM=$NS/gateway-nginx-conf
TMP=/tmp/gw-nginx.conf

echo "############ [1] 备份现状 ############"
kubectl -n $NS get cm gateway-nginx-conf -o jsonpath='{.data.nginx\.conf}' > "$TMP"
cp -f "$TMP" "/root/backup-gateway-nginx-conf.$(date +%Y%m%d%H%M).conf"
echo "现行站点数：$(grep -c 'server_name .*corp.local' "$TMP")"
for h in jaeger rancher openproject nexus; do
  printf "  %-12s %s\n" "$h" "$(grep -c "server_name $h.corp.local" "$TMP")"
done

echo
echo "############ [2] 取后端 ClusterIP ############"
JAEGER_IP=$(kubectl -n tracing get svc jaeger -o jsonpath='{.spec.clusterIP}')
RANCHER_IP=$(kubectl -n cattle-system get svc rancher -o jsonpath='{.spec.clusterIP}')
OPENPROJECT_IP=$(kubectl -n openproject get svc openproject-web -o jsonpath='{.spec.clusterIP}')
NEXUS_IP=$(kubectl -n nexus get svc nexus -o jsonpath='{.spec.clusterIP}')
echo "jaeger       $JAEGER_IP:16686"
echo "rancher      $RANCHER_IP:443  (https)"
echo "openproject  $OPENPROJECT_IP:80"
echo "nexus        $NEXUS_IP:8081"

echo
echo "############ [3] 插入 server 段 ############"
python3 - "$TMP" "$JAEGER_IP" "$RANCHER_IP" "$OPENPROJECT_IP" "$NEXUS_IP" <<'PY'
import sys, re
path, jaeger, rancher, op, nexus = sys.argv[1:6]
conf = open(path).read()

COMMON = """        ssl_certificate     /etc/nginx/tls/tls.crt;
        ssl_certificate_key /etc/nginx/tls/tls.key;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_session_cache shared:SSL:10m;
"""

def block(name, comment, backend, https=False, extra=""):
    inner = f"            proxy_pass https://$backend;\n" if https else "            proxy_pass http://$backend;\n"
    return f"""
    {comment}
    server {{
        listen 443 ssl;
        server_name {name}.corp.local;
{COMMON}        set $backend {backend};
        location = /healthz {{ access_log off; return 200 "ok"; }}
        location / {{
{inner}{extra}        }}
    }}
"""

blocks = {
 "jaeger": block("jaeger", "# Jaeger 追踪 UI（2026-12-12 补：此前缺 server 段 → 421）", f"{jaeger}:16686"),
 "rancher": block("rancher", "# Rancher（后端是 https，需要单独关掉 SNI 与证书校验）", f"{rancher}:443", https=True,
                  extra="            proxy_ssl_server_name off;\n            proxy_ssl_verify off;\n"),
 "openproject": block("openproject", "# OpenProject（项目管理，走 openproject-web）", f"{op}:80"),
 "nexus": block("nexus", "# Nexus 制品仓库", f"{nexus}:8081"),
}

added = []
for name, blk in blocks.items():
    if f"server_name {name}.corp.local" in conf:
        print(f"  跳过 {name}（已存在）")
        continue
    added.append((name, blk))

if not added:
    print("  没有需要新增的段")
    sys.exit(0)

marker = "    # 未匹配的域名"
if marker not in conf:
    sys.exit("找不到插入锚点（# 未匹配的域名）")
insert = "".join(blk for _, blk in added)
conf = conf.replace(marker, insert + "\n" + marker, 1)
open(path, "w").write(conf)
print("  已插入：" + ", ".join(n for n, _ in added))
PY

echo
echo "############ [4] 语法检查 ############"
POD=$(kubectl -n $NS get pod -l app=gateway -o jsonpath='{.items[0].metadata.name}')
kubectl -n $NS cp "$TMP" "$POD:/tmp/nginx-test.conf" >/dev/null 2>&1
kubectl -n $NS exec "$POD" -- nginx -t -c /tmp/nginx-test.conf 2>&1 | tail -3

echo
echo "############ [5] 应用并重启 ############"
kubectl -n $NS create cm gateway-nginx-conf --from-file=nginx.conf="$TMP" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n $NS rollout restart deploy/gateway
kubectl -n $NS rollout status deploy/gateway --timeout=120s

echo
echo "############ [6] 回归测试（全部 corp.local 域名）############"
sleep 3
for h in gitlab jenkins harbor sonar artifactory argocd keycloak ldapadmin podinfo webapp prometheus alertmanager thanos grafana kibana jaeger rancher openproject nexus; do
  code=$(curl -sk -o /dev/null -w "%{http_code}" --max-time 8 --resolve "$h.corp.local:443:192.168.200.210" "https://$h.corp.local/")
  printf "  %-14s %s\n" "$h" "$code"
done