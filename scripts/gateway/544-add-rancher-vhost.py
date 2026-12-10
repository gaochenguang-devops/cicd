#!/usr/bin/env python3
"""544-add-rancher-vhost.py —— 给 gateway 的 nginx.conf 插 rancher.corp.local（幂等）

前置：Rancher 已装在 cattle-system，Service rancher 的 ClusterIP 可从集群里现查。

与其它 14 个 vhost 的三点差别（都是 Rancher 的真实约束）：
  1) 后端是 HTTPS 不是 HTTP —— Rancher 开了 service.disableHTTP=true，只讲 TLS，
     所以 proxy_pass 必须写 https://$backend；
  2) 必须 proxy_ssl_server_name on —— Rancher 用内置 dynamiclistener 按 SNI 决定返回
     哪张证书，不发 SNI 会拿到默认证书或握手异常；
  3) 必须 proxy_ssl_verify off —— 后端证书是 dynamiclistener 自签（CN=dynamic），
     内部 CA 签不了，开校验必 502。

另外 proxy_read_timeout 提到 600s：/v3/subscribe 是长轮询，默认 60s 会被 nginx 掐断，
表现为 UI 里集群/节点状态"转圈不动"。

注意：本脚本只改 ConfigMap。因为 nginx.conf 是用 subPath 挂进去的、subPath 挂载不随
ConfigMap 更新而刷新，改完必须 rollout restart 才会生效 —— 见 545-rancher-domain.sh。
"""
import subprocess
import sys

DOMAIN = "rancher.corp.local"
ANCHOR = "    # 未匹配的域名"

ip = subprocess.run(
    ["kubectl", "-n", "cattle-system", "get", "svc", "rancher",
     "-o", "jsonpath={.spec.clusterIP}"],
    capture_output=True, text=True).stdout.strip()
if not ip:
    sys.exit("拿不到 rancher Service ClusterIP，确认 cattle-system 里 Rancher 已部署")

BACKEND = f"{ip}:443"
BLOCK = f"""    # Rancher 管理面
    # 与其它站点不同：后端是 HTTPS（Rancher service.disableHTTP=true，强制 TLS），
    # 且证书由 Rancher 内置 dynamiclistener 自签（CN=dynamic），故关闭校验。
    # WebSocket（/v3/subscribe）与 SSE 依赖 http 块全局的 Upgrade/Connection 与 proxy_buffering off。
    server {{
        listen 443 ssl;
        server_name {DOMAIN};
        ssl_certificate     /etc/nginx/tls/tls.crt;
        ssl_certificate_key /etc/nginx/tls/tls.key;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_session_cache shared:SSL:10m;
        set $backend {BACKEND};        # svc rancher.cattle-system:443  (https)
        proxy_ssl_server_name on;              # 必须：Rancher 按 SNI 决定返回哪张证书
        proxy_ssl_verify      off;             # 后端为 dynamiclistener 自签，无法用内部 CA 校验
        proxy_read_timeout    600s;            # /v3/subscribe 长连接
        proxy_send_timeout    600s;
        location = /healthz {{ access_log off; return 200 "ok\\n"; }}
        location / {{ proxy_pass https://$backend; }}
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
print("next: 545-rancher-domain.sh apply")