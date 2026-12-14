---
title: 网络运维手册
service: network
type: ops
env: [dev, test, prod]
version: Calico v3.32.3 / CoreDNS v1.11.3
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/metallb/, manifests/coredns/
---

# 网络运维手册

> 管三层：**集群内**（Calico + CoreDNS）、**南北向 VIP**（MetalLB）、**宿主与外部**（DNS、代理、路由）。这三层任何一个出了问题，症状都是"页面打不开"，但排查入口完全不同。

## 1. 运维边界

| 层 | 组件 | 我负责 |
| --- | --- | --- |
| Pod 网络 | Calico v3.32.3 | `10.244.0.0/16` 地址池、Pod 互通、NetworkPolicy |
| 服务发现 | CoreDNS v1.11.3 | 集群内 `*.svc.cluster.local` 解析、`corp.local` 转发 |
| 入口 VIP | MetalLB v0.14.9（L2） | 池 `192.168.200.200-215`、VIP 分配与 ARP 通告 |
| 宿主网络 | systemd-networkd / firewalld | 网卡、路由、`/etc/hosts` |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | CoreDNS | `kubectl -n kube-system get pod -l k8s-app=kube-dns` | 全 `Running` | 看 `kubectl logs`，常见是上游 DNS 不通 |
| 2 | 集群内解析 | `kubectl run dnstest --rm -it --image=busybox --restart=Never -- nslookup kubernetes.default` | 返回 `10.96.0.1` | 解析失败 = CoreDNS 或 kube-proxy 问题 |
| 3 | MetalLB | `kubectl -n metallb-system get pod` | `controller` + `speaker` 各 1 个 Running | speaker 挂了 VIP 就没人应答 ARP |
| 4 | VIP 池 | `kubectl -n metallb-system get ipaddresspool -o wide` | 池内地址未被占满 | 池耗尽时新 Service 一直 `Pending` |
| 5 | 3 个 LB 的 VIP | `kubectl get svc -A --field-selector spec.type=LoadBalancer` | `.200` / `.201` / `.210` 三个 | 见 §3 |
| 6 | 宿主到 VIP 连通 | `curl -sk -o /dev/null -w '%{http_code}' https://gitlab.corp.local` | 302 | 不通先 `ping 192.168.200.210` |

## 3. 三个 VIP 的归属（别搞混）

| VIP | Service | 用途 | 端口 |
| --- | --- | --- | --- |
| `192.168.200.210` | `gateway/gateway` | **19 个域名的主入口**，日常都走这个 | 80 / 443 |
| `192.168.200.201` | `ingress-nginx/ingress-nginx-controller` | 备用入口（cert-manager 签发用） | 80 / 443 |
| `192.168.200.200` | `istio-system/istio-ingressgateway` | Istio 网关（灰度/流量治理） | 80 / 443 |

> 这三个 Service 都开了 `allocateLoadBalancerNodePorts`，所以底层还各有隐式 nodePort（14 条 `KUBE-NODEPORTS` 规则）。见根 README §4.2。

## 4. 最坑的一件事：宿主代理污染 DNS

宿主上若配了 HTTP 代理，`*.corp.local` 会被解析成 `198.18.0.x` 之类的伪地址。后果：

- 网关上写 `resolver` + 域名后端 → **必然 502**
- 宿主机 `curl https://xxx.corp.local` 能通，但 Pod 内不通（反之亦然）

所以本集群约定：**网关后端一律用 ClusterIP 写死，不用 DNS**。Service 重建导致 IP 变化时，跑：

```bash
bash scripts/gateway/432-check-backend-ips.sh
```

它会打印 CM 里的后端 IP 与当前实际 IP 的差异。

## 5. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| CoreDNS | `kubectl -n kube-system logs -l k8s-app=kube-dns --tail=100` |
| MetalLB speaker | `kubectl -n metallb-system logs <speaker-pod> --tail=100`（看 ARP 通告） |
| Calico | `kubectl -n kube-system logs <calico-node-pod>` |
| kube-proxy | `kubectl -n kube-system logs <kube-proxy-pod>` |
| 指标 | Prometheus 抓 `kube-proxy`、`coredns`、`kubelet`；看板「网络与 DNS」 |
| 连通性 | blackbox-exporter 探 19 个域名（`probe_success`） |

## 6. 常见操作

```bash
# 看某个 Service 的 ClusterIP 与端口
kubectl get svc -n <ns> <name> -o wide

# 从集群内测某个后端通不通（临时 Pod，用完自动删）
kubectl run nettest --rm -it --image=busybox --restart=Never -- \
  sh -c 'wget -qO- --timeout=3 http://<ip>:<port>/healthz || echo FAIL'

# 看 Pod 的 IP 与所在节点
kubectl get pod -A -o wide | head

# 查 VIP 有没有被 ARP 应答（宿主上）
arping -c 3 192.168.200.210
```

## 7. 容量与限制

| 项 | 当前 | 说明 |
| --- | --- | --- |
| Pod CIDR | `10.244.0.0/16` | 单节点够用，约 6.5 万地址 |
| Service CIDR | `10.96.0.0/12` | 已用 92 个 Service |
| MetalLB 池 | `.200-.215`（16 个） | 已用 3 个，剩 13 个 |
| NetworkPolicy | 未启用默认拒绝 | 目前靠命名空间隔离，不是网络隔离 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每周 | 核对 `kubectl get svc -A` 里 ClusterIP 有没有漂移（漂了网关就 502） |
| 每月 | 检查 MetalLB 池余量；清理无主的 `EndpointSlice` |
| 每季 | 复盘 NetworkPolicy 缺口（当前无默认拒绝，属于安全债） |

## 9. 变更与回退

- 改 CoreDNS：改 `manifests/coredns/`（`40-coredns-corp-zone.yaml`）→ `kubectl apply` → `kubectl -n kube-system rollout restart deploy coredns`
- 改 MetalLB 池：改 `IPAddressPool` → apply，**已在用的 VIP 不会变**
- 回退：见 `05-回退/`；网络类回退基本就是 `git revert` + 重新 apply

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 域名全部打不开 | `curl -sk https://192.168.200.210 -H 'Host: gitlab.corp.local' -o /dev/null -w '%{http_code}'` | 网关挂了，不是网络问题 |
| 只有个别域名 502 | `bash scripts/gateway/432-check-backend-ips.sh` | 后端 ClusterIP 变了，CM 没更新 |
| 集群内服务名解析不了 | `kubectl -n kube-system get pod -l k8s-app=kube-dns` | CoreDNS 挂了或上游不可达 |
| 新 Service 一直 Pending（LB） | `kubectl -n metallb-system get ipaddresspool` | VIP 池耗尽 |
| Pod 之间不通 | `kubectl get pod -o wide` 看是否同节点 | Calico 异常，看 `calico-node` 日志 |