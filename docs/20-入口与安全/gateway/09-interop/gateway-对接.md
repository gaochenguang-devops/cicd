---
title: gateway 对接
service: gateway
type: interop
env: [all]
version: 1.27-alpine
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - gateway/
  - manifests/gateway/
---

# gateway 对接

## 1 我在链路里的位置

**L2 入口，全站唯一的外部入口。** 上游是浏览器，下游是 19 个后端（1 个是宿主进程）。

```
浏览器 ──► 192.168.200.210:443 ──► gateway(nginx 2 副本)
                                      │ server_name 匹配
                                      ├─► 17 个 ClusterIP（集群内产品）
                                      └─► 2 个宿主端口（gitlab:80、ldapadmin:8090）
```

## 2 上下游

| 方向 | 对象 | 契约 | 说明 |
|---|---|---|---|
| 上游 | 用户浏览器 | HTTPS 443，SNI | 自签证书，需信任或点继续 |
| 上游 | CoreDNS | `*.corp.local → 192.168.200.210` | DNS 错则打不到我 |
| 下游 | 19 个后端 | HTTP/HTTPS | 见第 3 节 |
| 下游 | Keycloak | 间接（登录跳转必经我） | 回调 URI 必须与外部域名一致 |
| 被监控 | Prometheus | 未直接抓 nginx 指标 | 缺口：可加 `nginx-prometheus-exporter` |

## 3 后端对照（实测 ClusterIP）

| 域名 | 后端 | 协议 | Basic | 备注 |
|---|---|---|---|---|
| gitlab | 192.168.200.12:80 | http | ✗ | 宿主 omnibus |
| jenkins | 10.96.84.76:80 | http | ✗ | → 8080 |
| harbor | 10.107.110.95:80 | http | ✗ | → 8080 |
| sonar | 10.96.49.186:9000 | http | ✗ | — |
| artifactory | 10.109.31.47:8082 | http | ✗ | router |
| argocd | 10.101.14.25:80 | http | ✗ | — |
| keycloak | 10.102.197.7:80 | http | ✗ | → 8080 |
| ldapadmin | 192.168.200.12:8090 | http | ✗ | 宿主 podman |
| longhorn | 10.97.68.0:80 | http | ✓ | — |
| prometheus | 10.98.134.245:9090 | http | ✓ | — |
| alertmanager | 10.103.87.112:9093 | http | ✓ | — |
| thanos | 10.100.39.106:10902 | http | ✓ | query |
| grafana | 10.106.157.157:3000 | http | ✗ | — |
| kibana | 10.99.63.50:5601 | http | ✓ | — |
| jaeger | 10.97.226.212:16686 | http | ✗ | — |
| kiali | 10.100.193.35:20001 | http | ✓ | — |
| rancher | 10.106.240.79:443 | **https** | ✗ | `proxy_ssl_server_name off` |
| openproject | 10.100.174.45:80 | http | ✗ | — |
| nexus | 10.109.163.229:8081 | http | ✗ | — |

**21 个 server 块**（含 1 个 80 跳转 + 1 个 default_server），实际对外 19 个域名。podinfo / webapp 已删除。

## 4 关键配置

```nginx
# 唯一的 https 上游（rancher 自签 443）
server {
    listen 443 ssl;
    server_name rancher.corp.local;
    set $backend 10.106.240.79:443;
    location / {
        proxy_pass https://$backend;
        proxy_ssl_server_name off;          # 上游证书 CN 不匹配时必须关
        proxy_set_header Host $host;
    }
}
```

三个必带 header：`Host`、`X-Forwarded-For`、`X-Forwarded-Proto https`。缺最后一个会让后端生成 `http://` 链接，浏览器直接拦。

## 5 自检

```bash
# ① 语法（改配置后第一步，必须）
kubectl -n gateway exec deploy/gateway -- nginx -t
# 看到什么算成功：test is successful

# ② 已加载的配置里有没有你的域名
kubectl -n gateway exec deploy/gateway -- nginx -T | grep -c server_name
# 看到什么算成功：数字与预期一致（当前 21）

# ③ 逐域名探活
for d in gitlab jenkins harbor sonar artifactory argocd keycloak grafana jaeger rancher openproject nexus; do
  printf '%-12s %s\n' "$d" "$(curl -k -o /dev/null -s -w '%{http_code}' https://$d.corp.local/)"; done
# 看到什么算成功：200/302；502=后端死，000=gateway 死

# ④ 后端 IP 是否已过期
kubectl -n gateway exec deploy/gateway -- sh -c \
  "grep -oE '10\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+' /etc/nginx/nginx.conf | sort -u" | while read a; do
    ip=${a%%:*}; kubectl get svc -A -o wide | grep -q "$ip" || echo "STALE $a"; done
# 看到什么算成功：无 STALE 输出

# ⑤ 证书有效期
echo | openssl s_client -connect 192.168.200.210:443 -servername grafana.corp.local 2>/dev/null | openssl x509 -noout -dates
# 看到什么算成功：notAfter 在未来
```

## 6 相关

- [gateway 说明](../01-guide/gateway-说明.md)
- [流量走向与故障排查](../06-runbook/流量走向与故障排查.md)
- [访问层与证书](../08-design/访问层与证书.md)
- [入口与域名对接](../../../70-关联与对接/interop/07-config/入口与域名对接.md)
- [network 对接](../../../10-平台基础/network/09-interop/network-对接.md)
