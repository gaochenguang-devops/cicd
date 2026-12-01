#!/usr/bin/env python3
# 在 gateway 的 nginx.conf 里插入 openproject.corp.local 的 server 段（幂等）
import subprocess, sys

BACKEND = "10.100.174.45:80"
BLOCK = f"""    server {{
        listen 443 ssl;
        server_name openproject.corp.local;
        ssl_certificate     /etc/nginx/tls/tls.crt;
        ssl_certificate_key /etc/nginx/tls/tls.key;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_session_cache shared:SSL:10m;
        set $backend {BACKEND};                # svc openproject-web.openproject:80 -> 8080
        location = /healthz {{ access_log off; return 200 "ok\\n"; }}
        location / {{ proxy_pass http://$backend; }}
    }}

"""

conf = subprocess.run(
    ["kubectl", "-n", "gateway", "get", "cm", "gateway-nginx-conf",
     "-o", "jsonpath={.data.nginx\\.conf}"],
    capture_output=True, text=True, check=True).stdout

if "openproject.corp.local" in conf:
    print("already present, skip")
    sys.exit(0)

marker = "    # 未匹配的域名"
if marker not in conf:
    print("marker not found, abort")
    sys.exit(1)

open("/root/backup-gateway-nginx.conf", "w").write(conf)
conf = conf.replace(marker, BLOCK + marker, 1)
open("/tmp/nginx.conf", "w").write(conf)
print("inserted, bytes=", len(conf))
