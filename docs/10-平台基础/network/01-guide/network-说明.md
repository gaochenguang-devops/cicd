---
title: network 是什么
service: network
type: guide
env: [dev, test, prod]
version: 0.14.9
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/infra/
---

# network 是什么

## 1. 一句话

**集群「怎么被访问到」和「域名怎么解析」这两件事的实现**：由 MetalLB 提供一个虚拟 IP，由 CoreDNS 负责把 `*.corp.local` 解析到这个 IP，由 gateway（nginx）在 IP 上按域名分流到各个服务。

注意：**network 不是一个软件**，它是三层拼起来的能力。真正跑着的只有 MetalLB（`metallb-system`）和 CoreDNS（`kube-system`），gateway 是另一个产品（见 `20-入口与安全/gateway/`）。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 内网一个固定 IP 承载全部 Web 服务（`192.168.200.210:443`） | 公网访问（没有公网 IP，也没有 NAT 映射） |
| 域名解析（`jenkins.corp.local` → VIP） | 权威 DNS（没建 DNS 服务器，靠 CoreDNS 的 hosts + 客户端改 hosts） |
| 服务间用名字互访（`http://harbor.harbor.svc`） | 跨集群/跨机房网络 |
| LoadBalancer 类型 Service 能拿到 IP | 出网代理（Pod 访问外网走节点 NAT，无白名单管控） |

## 3. 在你这套环境里长什么样

```
浏览器 / curl
   │  DNS: 谁解析 *.corp.local？
   │    ├── 集群内 Pod → CoreDNS（corp.hosts 里写死了 21 条）
   │    └── 你的电脑   → 需要自己改 hosts（没有权威 DNS）
   ▼
192.168.200.210:443   ← MetalLB 分配给 gateway 的 VIP
   │
   ▼
gateway（nginx，2 副本，ns gateway）
   │  按 server_name 分流
   ├── jenkins.corp.local   → jenkins.jenkins.svc:8080
   ├── harbor.corp.local    → harbor-core.harbor.svc:80
   ├── argocd.corp.local    → argocd-server.argocd.svc:443
   └── … 共 20 个站点
```

| 组件 | 版本 | 位置 | 作用 |
|---|---|---|---|
| MetalLB | v0.14.9 | `metallb-system` | L2 模式，从地址池里给 `type: LoadBalancer` 的 Service 分配 IP |
| CoreDNS | v1.11.3 | `kube-system` | 集群内 DNS；额外挂了一个 `corp.hosts`，把 `*.corp.local` 指到 gateway |
| IPAddressPool | — | `metallb-system` | 可用 IP 范围：`192.168.200.200-192.168.200.220` |

已占用的 VIP：

| IP | 用途 |
|---|---|
| `192.168.200.201` | Longhorn UI（`longhorn.corp.local`，走 ingress-nginx 的 LoadBalancer） |
| `192.168.200.210` | 全部 `*.corp.local` 站点的入口（gateway） |

## 4. 必须知道的 4 个概念

**VIP（虚拟 IP）**：一个不属于任何机器网卡、但能 ping 通并能建连的 IP。MetalLB 通过 ARP 宣告「这个 IP 在我这」，交换机就把包送过来。

**L2 模式**：MetalLB 最简单的模式，靠 ARP 抢 IP。缺点是所有流量都走同一台机器，没有真正的负载分担——本环境单节点，正好无所谓。

**server_name（nginx）**：同一 IP 上区分域名的依据。请求头里 `Host: jenkins.corp.local` 命中哪个 `server` 块，就转发到哪个后端。**访问时域名必须对**，用 IP 直接访问会命中 default 站点。

**CoreDNS 的 hosts 段**：`corp.hosts` 是一个 ConfigMap，内容就是「IP 域名」对照表。Pod 里 `curl https://jenkins.corp.local` 能通，靠的就是它。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| gateway | 消费 VIP，是真正处理流量的那一层 |
| ingress-nginx | 也申请了 LoadBalancer，占了 `192.168.200.201` |
| cert-manager | 证书 SAN 必须包含对应域名，否则浏览器报证书不匹配 |
| 所有需要被访问的产品 | 每个新站点都要在 gateway + CoreDNS 两处登记 |
| 宿主机防火墙 | `firewalld` 必须放行 443 和 80 |

## 6. 从哪进去

没有 UI。查状态用命令：

```bash
kubectl -n metallb-system get ipaddresspool -o yaml | grep -A5 addresses
kubectl get svc -A | grep LoadBalancer
kubectl -n kube-system get cm coredns -o yaml | grep -A25 'corp.local'
```

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 域名打不开，但 IP 能开 | DNS：客户端 hosts 没配，或 CoreDNS 里没有这条 |
| `ping 192.168.200.210` 不通 | MetalLB 没宣告：`kubectl -n metallb-system logs` |
| 打开是 nginx 默认页 / 404 | 域名拼错，或 gateway 里没有这个 `server_name` |
| 502 | 域名对了但后端不通：看 gateway 日志的 `upstream` 报错 |
| 证书报警告 | 证书 SAN 不含该域名，见 `20-入口与安全/gateway/08-design/访问层与证书.md` |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 加一个新域名要改哪几处 | [`03-usage/network-使用手册.md`](../03-usage/network-使用手册.md) |
| 流量完整走向、出问题怎么分层定位 | [`../../20-入口与安全/gateway/06-runbook/流量走向与故障排查.md`](../../../20-入口与安全/gateway/06-runbook/流量走向与故障排查.md) |
| CI/CD 链路上有哪些网络边 | [`08-design/CI-CD网络流量.md`](../08-design/CI-CD网络流量.md) |
