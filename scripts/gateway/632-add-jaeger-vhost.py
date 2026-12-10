#!/usr/bin/env python3
"""632-add-jaeger-vhost.py —— 给 gateway 的 nginx.conf 插 jaeger.corp.local（幂等）

前置：Jaeger 已装在 tracing 命名空间，Service jaeger 的 ClusterIP 现查。

与 rancher.corp.local 那个块的差别（Jaeger 是纯 HTTP，比 Rancher 简单）：
  1) 后端是 http:// —— Jaeger 的 query 端口 16686 默认不带 TLS；
  2) 不需要 proxy_ssl_server_name / proxy_ssl_verify；
  3) proxy_read_timeout 给到 120s —— 查大时间跨度、带大量 span 的 trace 时，
     后端要扫 Badger 并拼 JSON，默认 60s 偶尔会被掐断，表现为 UI 白屏。

注意：nginx.conf 是 subPath 挂进 Pod 的，subPath 不随 ConfigMap 更新刷新，
改完必须 rollout restart deploy/gateway，见 633-jaeger-domain.sh。
"""
import subprocess
import sys

DOMAIN = "jaeger.corp.local"
ANCHOR = "    # 未匹配的域名"

ip = subprocess.run(
    ["kubectl", "-n", "tracing", "get", "svc", "jaeger",
     "-o", "jsonpath={.spec.clusterIP}"],
    capture_output=True, text=True).stdout.strip()
if not ip:
    sys.exit("拿不到 jaeger Service ClusterIP，确认 tracing 里 Jaeger 已部署（631-jaeger-install.sh install）")

BACKEND = f"{ip}:16686"
BLOCK = f"""    # Jaeger 分布式追踪 UI
    # 后端走 HTTP：Jaeger v2 的 query 端口 16686 默认不启用 TLS。
    # 超时放到 120s：查长时间范围 + 大 trace 时后端要扫 Badger 并拼 JSON。
    server {{
        listen 443 ssl;
        server_name {DOMAIN};
        ssl_certificate     /etc/nginx/tls/tls.crt;
        ssl_certificate_key /etc/nginx/tls/tls.key;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_session_cache shared:SSL:10m;
        set $backend {BACKEND};        # svc jaeger.tracing:16686  (http)
        proxy_read_timeout    120s;
        proxy_send_timeout    120s;
        location = /healthz {{ access_log off; return 200 "ok\\n"; }}
        location / {{ proxy_pass http://$backend; }}
    }}

"""

conf = subprocess.run(
    ["kubectl", "-n", "gateway", "get", "cm", "gateway-nginx-conf",
     "-o", "jsonpath={.data.nginx\\.conf}"],
    capture_output=True, text=True, check=True).stdout

if f"server_name {DOMAIN};" in conf:
    print(f"already present ({DOMAIN} -> {BACKEND}), skip")
    sys.exit(0)

if ANCHOR not in conf:
    sys.exit(f"锚点 {ANCHOR!r} 未找到，配置结构与预期不符，放弃修改")

conf = conf.replace(ANCHOR, BLOCK + ANCHOR, 1)
open("/tmp/nginx.conf.new", "w", encoding="utf-8").write(conf)
print(f"inserted {DOMAIN} -> {BACKEND}, chars={len(conf)}")
print("next: 633-jaeger-domain.sh apply")