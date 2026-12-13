---
title: network 使用手册
service: network
type: usage
env: [dev, test, prod]
version: 0.14.9
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/infra/
---

# network 使用手册

> 这份手册只教两件事：**新增一个域名**、**域名不通时怎么一步步查**。其余网络知识看 [`01-guide/network-说明.md`](../01-guide/network-说明.md)。

## 1. 开始之前

```bash
kubectl -n metallb-system get pods             # controller/speaker 都 Running
kubectl get svc -A | grep LoadBalancer         # 应该有 192.168.200.201 / .210
curl -sk -o /dev/null -w '%{http_code}\n' https://jenkins.corp.local   # 200/302/401 都算通
```

**判据**：三条都正常，说明网络底座是好的，问题在你要加的那个站点上。

## 2. 第一次上手：新增一个域名（4 步，约 5 分钟）

以 `demo.corp.local` → `demo-app` 命名空间里的 `web:80` 为例。

### 第 1 步：在 gateway 加 server 块

编辑 `manifests/gateway/` 下的站点配置（每个站点一个 conf），加：

```nginx
server {
    listen 443 ssl;
    server_name demo.corp.local;

    ssl_certificate     /etc/nginx/tls/tls.crt;
    ssl_certificate_key /etc/nginx/tls/tls.key;

    location / {
        proxy_pass http://web.demo-app.svc.cluster.local:80;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

**为什么必须写 `proxy_set_header Host $host`**：不写的话后端收到的是 `demo-app.svc` 而不是 `demo.corp.local`，很多应用会因此生成错误的跳转地址（典型症状：登录后跳到内部域名，打不开）。

### 第 2 步：让 Pod 能解析这个域名

```bash
kubectl -n kube-system get cm coredns -o yaml > /tmp/coredns.yaml
# 在 corp.hosts 段末尾加一行，注意 IP 是 gateway 的 VIP
#   192.168.200.210  demo.corp.local
kubectl -n kube-system apply -f /tmp/coredns.yaml
kubectl -n kube-system rollout restart deploy/coredns
```

验证（在任意 Pod 里）：

```bash
kubectl -n demo run dns-test --rm -it --image=harbor.corp.local/library/busybox:1.36 --restart=Never -- nslookup demo.corp.local
```

**成功标志**：`Address: 192.168.200.210`。

### 第 3 步：证书加上这个域名

证书是 `CN=gateway.corp.local` 的泛域名/多 SAN 证书。**如果 SAN 里没有 `demo.corp.local`，浏览器会报证书错误**。

```bash
kubectl -n gateway get secret gateway-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -text | grep -A2 'Subject Alternative Name'
```

看到 SAN 里有 `DNS:demo.corp.local` 才算完。没有就要重新签发（见 [`gateway/08-design/访问层与证书.md`](../../../20-入口与安全/gateway/08-design/访问层与证书.md)），签发后 `kubectl -n gateway rollout restart deploy/gateway`。

**临时绕过**：`curl -k` 或浏览器点「继续访问」。生产不能这么干。

### 第 4 步：客户端能解析

你的电脑（不是集群）访问 `https://demo.corp.local` 需要改本机 hosts：

```
# Windows: C:\Windows\System32\drivers\etc\hosts
# macOS/Linux: /etc/hosts
192.168.200.210  demo.corp.local
```

**成功标志**：`curl -k -o /dev/null -w '%{http_code}\n' https://demo.corp.local` 返回 200/302/401。

## 3. 日常任务

### 任务 A：查某个域名现在指向哪

```bash
kubectl -n gateway exec deploy/gateway -- nginx -T 2>/dev/null | grep -A3 'server_name demo.corp.local'
```

**看到什么**：`server_name` 和下面的 `proxy_pass`，就是它的真实后端。

### 任务 B：域名不通，五步定位

按顺序做，每一步都能排除一层：

```bash
# ① DNS 解析对了吗
nslookup jenkins.corp.local
#   不对 → 改客户端 hosts / 查 CoreDNS corp.hosts

# ② VIP 通吗
ping -c2 192.168.200.210
#   不通 → MetalLB 没宣告：kubectl -n metallb-system logs deploy/metallb-controller

# ③ 443 端口开吗
curl -sk -o /dev/null -w '%{http_code}\n' https://192.168.200.210 -H 'Host: jenkins.corp.local'
#   000 → gateway Pod 挂了或没监听

# ④ gateway 里有这个站点吗
kubectl -n gateway logs deploy/gateway --tail=50 | grep jenkins
#   没有该 server_name → 配置没加载，nginx -t 检查语法

# ⑤ 后端通吗
kubectl -n jenkins get svc jenkins
kubectl -n gateway exec deploy/gateway -- wget -qO- http://jenkins.jenkins.svc:8080/login | head -3
#   不通 → 问题不在网络，在 jenkins 本身
```

### 任务 C：加一个 LoadBalancer 类型的 Service

```bash
kubectl -n demo patch svc web -p '{"spec":{"type":"LoadBalancer"}}'
kubectl -n demo get svc web -w        # 等 EXTERNAL-IP 出现
```

**注意**：地址池只有 `192.168.200.200-220`，已被占用 2 个。用之前先看还剩哪些：

```bash
kubectl -n metallb-system get ipaddresspool -o yaml | grep -A3 addresses
kubectl get svc -A -o wide | grep -o '192\.168\.200\.[0-9]*' | sort -u
```

**本环境不鼓励新建 LoadBalancer**：NodePort 已全部改成 ClusterIP，新服务统一走 gateway 反代，省 IP 也好管证书。

### 任务 D：改完配置让它生效

```bash
kubectl -n gateway rollout restart deploy/gateway
kubectl -n gateway rollout status deploy/gateway --timeout=180s
```

**为什么会中断**：gateway 是 2 副本，滚动重启期间至少 1 个在服务，理论上不断流。但如果 `maxUnavailable` 配成 1 且副本只有 2，会有几百毫秒的抖动。

改之前先自检语法（不重启也能验）：

```bash
kubectl -n gateway exec deploy/gateway -- nginx -t
```

**成功标志**：`syntax is ok` + `test is successful`。有错就不要重启，否则新 Pod 起不来、旧 Pod 被删，直接全站 502。

## 4. 权限与角色

| 谁 | 能做什么 |
|---|---|
| root | 改 MetalLB 地址池、CoreDNS、gateway 全部配置 |
| 普通用户 | 只能查（`get`/`describe`/`logs`） |

**改 CoreDNS 和 gateway 等于改全站入口**，必须先在测试域名上验证一遍。

## 5. 三条红线

1. **不要在 `nginx -t` 没过的时候重启 gateway**。滚动更新会先把新 Pod 拉起，起不来就卡住，旧 Pod 还在但不会再更新；如果同时手动删了旧 Pod，全站立刻 502。
2. **不要让两个站点用同一个 `server_name`**。nginx 会用第一个匹配，后加的那个永远不生效，排查时极难发现。
3. **不要给 `*.corp.local` 配一个和现有 VIP 冲突的 LoadBalancer**。MetalLB 会报 `no available IPs` 或出现 ARP 冲突（两个 Pod 抢同一个 IP），表现为「时通时不通」。

## 6. 我卡住了去哪查

| 卡在哪 | 去哪 |
|---|---|
| 五步定位做完还是不通 | [`gateway/06-runbook/流量走向与故障排查.md`](../../../20-入口与安全/gateway/06-runbook/流量走向与故障排查.md) 的「六步分层定位」 |
| 证书问题 | [`gateway/08-design/访问层与证书.md`](../../../20-入口与安全/gateway/08-design/访问层与证书.md) |
| 想知道 CI/CD 链路有哪些网络边 | [`08-design/CI-CD网络流量.md`](../08-design/CI-CD网络流量.md) |
