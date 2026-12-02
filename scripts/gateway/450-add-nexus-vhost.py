#!/usr/bin/env python3
"""450-add-nexus-vhost.py —— 给 gateway 的 nginx.conf 插 nexus.corp.local（幂等）

与 440-add-openproject-vhost.py 的差别，都是 Nexus 的真实要求：
  1) 后端写 ClusterIP 硬编码（域名会被 DNS 污染成 198.18.0.x，见网关注释）；
  2) client_max_body_size 0 + proxy_request_buffering off：Nexus 要接大 jar / docker layer；
  3) 长超时：首次 proxy 拉 Maven Central 很慢，默认 60s 会 504；
  4) 显式带 Host + X-Forwarded-Proto，Nexus 的 base URL 和重定向才不会错。
"""
import subprocess
import sys

DOMAIN = "nexus.corp.local"

ip = subprocess.run(
    ["kubectl", "-n", "nexus", "get", "svc", "nexus", "-o", "jsonpath={.spec.clusterIP}"],
    capture_output=True, text=True, check=True).stdout.strip()
if not ip:
    sys.exit("拿不到 nexus Service ClusterIP，先确认 manifests/nexus 已 apply")

BACKEND = f"{ip}:8081"
BLOCK = f"""    server {{
        listen 443 ssl;
        server_name {DOMAIN};
        ssl_certificate     /etc/nginx/tls/tls.crt;
        ssl_certificate_key /etc/nginx/tls/tls.key;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_session_cache shared:SSL:10m;
        set $backend {BACKEND};                # svc nexus.nexus:8081
        client_max_body_size 0;                # Nexus 上传 jar / layer 不设上限
        proxy_request_buffering off;
        proxy_read_timeout 600s;
        proxy_send_timeout 600s;
        location = /healthz {{ access_log off; return 200 "ok\\n"; }}
        location / {{
            proxy_set_header Host              $host;
            proxy_set_header X-Real-IP         $remote_addr;
            proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto https;
            proxy_pass http://$backend;
        }}
    }}

"""

conf = subprocess.run(
    ["kubectl", "-n", "gateway", "get", "cm", "gateway-nginx-conf",
     "-o", "jsonpath={.data.nginx\\.conf}"],
    capture_output=True, text=True, check=True).stdout

if DOMAIN in conf:
    print(f"already present ({DOMAIN} -> {BACKEND}), skip")
    sys.exit(0)

marker = "    # 未匹配的域名"
if marker not in conf:
    print("marker not found, abort")
    sys.exit(1)

open("/root/backup-gateway-nginx-before-nexus.conf", "w").write(conf)
conf = conf.replace(marker, BLOCK + marker, 1)
open("/tmp/nginx.conf", "w").write(conf)
print(f"inserted {DOMAIN} -> {BACKEND}, bytes={len(conf)}")
