---
title: gateway 是什么
service: gateway
type: guide
env: [dev, test, prod]
version: 1.27
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/gateway/
---

# gateway 是什么

## 1. 一句话

**全站唯一的对外入口**：一个 nginx（2 副本），在 `192.168.200.210:443` 上按域名把请求分给 20 个内部服务，同时负责 TLS 终止、Basic Auth、访问白名单。

所有 `*.corp.local` 都是它一个程序在扛——**它挂了，全站就都打不开**（包括 Jenkins、Harbor、Grafana、Rancher）。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 一个 IP + 一张证书服务全部站点 | 应用自身的登录鉴权（那是 Keycloak / 各自账户的事） |
| 统一 TLS 终止，后端可以走 http | 七层之外的防护（WAF、限流只有基础配置） |
| 统一的 Basic Auth 兜底（防裸奔） | 细粒度权限（不区分用户，只有「能进/不能进」） |
| 后端变更时只改一处 | 灰度发布（没有按比例分流，要做走 Istio） |

## 3. 在你这套环境里长什么样

```
浏览器
  │ https://xxx.corp.local:443
  ▼
192.168.200.210  ← MetalLB VIP
  ▼
gateway Pod（nginx:1.27-alpine，2 副本，ns gateway）
  ├── /etc/nginx/conf.d/<站点>.conf   每个域名一个 server 块
  ├── /etc/nginx/tls/                 证书 tls.crt / tls.key
  └── /etc/nginx/auth/                htpasswd（Basic Auth）
  ▼
后端 Service（ClusterIP）→ Pod
```

| 项 | 值 |
|---|---|
| 版本 | `library/nginx:1.27-alpine` |
| 副本 | 2（滚动更新期间至少 1 个在线） |
| 命名空间 | `gateway` |
| 对外 | `https://<站点>.corp.local`，统一 `192.168.200.210:443` |
| 证书 | `CN=gateway.corp.local`，SAN 覆盖全部在用域名 |
| 认证 | Basic Auth，用户名 `monitoring`，密码在 `.env` 的 `GATEWAY_BASIC_PASS` |

20 个站点：

```
alertmanager  argocd    artifactory  gitlab    grafana     harbor
jaeger        jenkins   keycloak     kiali     kibana      ldapadmin
longhorn      nexus     openproject  prometheus  rancher    sonar
thanos        （podinfo / webapp 已下线，配置里可能残留）
```

## 4. 必须知道的 4 个概念

**server_name**：nginx 用它判断「这个请求是找哪个站点」。请求没带对 `Host` 头就落到 default server（表现为打开是 nginx 欢迎页或 404）。

**proxy_pass**：`server` 块里指定后端地址。写 `http://svc.ns.svc.cluster.local:port` 走集群 DNS；写 IP 则换 Pod 就失效。

**TLS 终止**：浏览器到 gateway 是 https，gateway 到后端是 http。所以后端应用不需要自己配证书，但也意味着**集群内网是明文**。

**htpasswd**：Basic Auth 的账号文件。它不是 Keycloak，不能做 SSO，只是「一道门」，挡的是「知道域名就能进」的裸奔状态。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| MetalLB / CoreDNS | VIP 从 MetalLB 来，域名解析靠 CoreDNS 的 `corp.hosts` |
| Keycloak | 大部分站点是「gateway 挡一层 + 应用自己走 Keycloak SSO」两道 |
| cert-manager | 证书签发方；也可手工换证书（当前是手工挂 secret） |
| 每个产品 | 新增站点必须改 gateway，否则域名打不开 |
| 可观测 | gateway 自身日志进 ELK；`expected-status.tsv` 作为健康基线被巡检脚本使用 |

## 6. 从哪进去

没有管理 UI。运维入口是命令：

```bash
kubectl -n gateway get pod,svc
kubectl -n gateway exec deploy/gateway -- nginx -t
kubectl -n gateway exec deploy/gateway -- nginx -T | less
```

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 全站打不开 | gateway Pod 挂了：`kubectl -n gateway get pod` |
| 某个站点 502 | 后端不通：看 gateway 日志里的 `upstream` 报错 |
| 某个站点 404 / 默认页 | `server_name` 没配或拼错 |
| 证书警告 | SAN 不含该域名，见 `08-design/访问层与证书.md` |
| 401 弹窗反复出现 | Basic Auth 密码错，或某些站点不该开 auth |
| 改完配置没生效 | 没重启 Pod（nginx 不热加载挂载的 conf，除非用 reload 机制） |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 加站点、改配置、怎么安全重载 | [`03-usage/gateway-使用手册.md`](../03-usage/gateway-使用手册.md) |
| 证书怎么换、SAN 要含哪些 | [`08-design/访问层与证书.md`](../08-design/访问层与证书.md) |
| 流量完整走向 + 排障剧本 | [`06-runbook/流量走向与故障排查.md`](../06-runbook/流量走向与故障排查.md) |
| 为什么不用 ingress-nginx 统一入口 | [`08-design/访问层与证书.md`](../08-design/访问层与证书.md) §选型 |
