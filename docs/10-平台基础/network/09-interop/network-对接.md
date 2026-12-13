---
title: network 对接
service: network
type: interop
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/network/
---

# network 对接

## 1 我在链路里的位置

**L1 底座里的「寻址层」**：CoreDNS 决定「域名去哪」，Calico 决定「Pod 之间怎么通」，MetalLB 决定「谁拿外网 IP」。

```
浏览器 / 外部
  │  *.corp.local → 192.168.200.210（CoreDNS corp.hosts 写死）
  ▼
MetalLB（池 192.168.200.200-220）
  ├── 210 → gateway
  └── 201 → ingress-nginx
  ▼
Calico（Pod 网段 10.244.0.0/16）
  ├── Pod ↔ Pod 同网段直通
  └── Service ClusterIP 10.96.0.0/12（kube-proxy）
  ▼
CoreDNS（10.96.0.10）
  ├── *.corp.local → corp.hosts（静态）
  └── *.svc.cluster.local → Service
```

## 2 上下游

| 方向 | 对象 | 契约 | 说明 |
|---|---|---|---|
| 下游 | gateway | `192.168.200.210:443` 由 MetalLB 分配 | IP 变了全站域名失效 |
| 下游 | ingress-nginx | `192.168.200.201` | longhorn.corp.local 的第二条路 |
| 下游 | 全部产品 | `*.svc.cluster.local` 解析 | 解析失败 = 所有服务间调用挂 |
| 下游 | prometheus | 9153 抓 CoreDNS | — |
| 上游 | 宿主网卡 / 路由 | — | 物理网络断了一切断 |

## 3 对接细节

| 项 | 值 | 改错的后果 |
|---|---|---|
| `corp.hosts` 段 | `192.168.200.210 <域名>.corp.local` 逐行 | 改漏一个 → 该域名 `NXDOMAIN` |
| 上游 DNS | 宿主 `/etc/resolv.conf` | 全集群外部域名解析失败（拉镜像、调 webhook 都会挂） |
| MetalLB 池 | `192.168.200.200-220` | 池耗尽 → 新 LoadBalancer Service 永远 `<pending>` |
| Pod CIDR | `10.244.0.0/16` | 与宿主网段冲突 → 随机不通 |
| Service CIDR | `10.96.0.0/12` | gateway 里写死的 ClusterIP 都在这段 |

**gateway 里 20 个后端 IP 全部落在 `10.96.0.0/12`**，Service 重建就会变——这是 [对接矩阵 §3](../../../70-关联与对接/interop/07-config/对接矩阵.md) 记录的硬编码债。

## 4 关键配置

```yaml
# CoreDNS 的 corp.hosts（ConfigMap kube-system/coredns）
hosts {
    192.168.200.210 gitlab.corp.local
    192.168.200.210 jenkins.corp.local
    # … 每个域名一行，漏一行就是 NXDOMAIN
    fallthrough
}
```

## 5 自检

```bash
# ① 集群内解析
kubectl run -it --rm dnstest --image=busybox:1.36 --restart=Never -- \
  nslookup grafana.corp.local
# 看到什么算成功：Address: 192.168.200.210

# ② Service 解析
kubectl run -it --rm dnstest2 --image=busybox:1.36 --restart=Never -- \
  nslookup prometheus.monitoring.svc.cluster.local
# 看到什么算成功：返回对应 ClusterIP

# ③ MetalLB 有没有分到 IP
kubectl -n gateway get svc -o wide
# 看到什么算成功：EXTERNAL-IP = 192.168.200.210（不是 <pending>）

# ④ 跨 Pod 连通性
kubectl -n maven-gitops-test exec deploy/$(kubectl -n maven-gitops-test get deploy -o name | head -1 | cut -d/ -f2) -- \
  wget -qO- --timeout=3 http://keycloak.keycloak.svc.cluster.local/ | head -c 50
# 看到什么算成功：返回 HTML 或 302 内容，不是 timeout

# ⑤ 外部出网（拉镜像依赖）
kubectl run -it --rm nettest --image=busybox:1.36 --restart=Never -- \
  wget -qO- --timeout=5 http://mirrors.aliyun.com | head -c 30
# 看到什么算成功：有内容返回
```

## 6 相关

- [network 说明](../01-guide/network-说明.md)
- [CI-CD 网络流量](../08-design/CI-CD网络流量.md)
- [入口与域名对接](../../../70-关联与对接/interop/07-config/入口与域名对接.md)
- [kubernetes 对接](../../kubernetes/09-interop/kubernetes-对接.md)
