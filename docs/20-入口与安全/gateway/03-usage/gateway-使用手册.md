---
title: gateway 使用手册
service: gateway
type: usage
env: [dev, test, prod]
version: 1.27
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/gateway/
---

# gateway 使用手册

> 这份手册的主线是「**改配置 → 验证 → 重载 → 验证**」。gateway 是全站单点，任何一次误操作都是全站事故，所以每一步都要求先验证再动手。

## 1. 开始之前

```bash
kubectl -n gateway get pod -o wide        # 2/2 Running
kubectl -n gateway exec deploy/gateway -- nginx -t
curl -sk -o /dev/null -w '%{http_code}\n' https://jenkins.corp.local
```

**判据**：`nginx -t` 输出 `test is successful`，随机抽一个站点返回 200/302/401。

## 2. 第一次上手：加一个站点（约 10 分钟）

### 第 1 步：写 server 块

在 `manifests/gateway/` 下新建 `<站点>.conf`：

```nginx
server {
    listen 443 ssl;
    server_name demo.corp.local;

    ssl_certificate     /etc/nginx/tls/tls.crt;
    ssl_certificate_key /etc/nginx/tls/tls.key;
    ssl_protocols       TLSv1.2 TLSv1.3;

    access_log /var/log/nginx/demo.access.log;
    error_log  /var/log/nginx/demo.error.log warn;

    location / {
        proxy_pass http://web.demo-app.svc.cluster.local:80;
        proxy_http_version 1.1;
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 300s;
    }
}
```

三个参数解释清楚，少一个都会出问题：

| 参数 | 不写会怎样 |
|---|---|
| `proxy_set_header Host $host` | 后端生成的重定向地址变成内部域名，登录后跳转失败 |
| `X-Forwarded-Proto $scheme` | 后端以为是 http，生成 `http://` 链接，混合内容被浏览器拦 |
| `proxy_read_timeout 300s` | 默认 60s，导出/构建类长请求会 504 |

### 第 2 步：加载进 Pod 并语法自检（不重启）

```bash
# 把新 conf 拷进运行中的 Pod
kubectl -n gateway cp manifests/gateway/demo.conf gateway-<pod名>:/etc/nginx/conf.d/demo.conf
kubectl -n gateway exec deploy/gateway -- nginx -t
```

**成功标志**：`test is successful`。**失败就停手**，按报错改，不要重启。

### 第 3 步：重载（不断流）

```bash
kubectl -n gateway exec deploy/gateway -- nginx -s reload
```

**为什么用 `reload` 而不是 `rollout restart`**：`reload` 是 nginx 自己平滑换 worker，旧连接处理完才退，**零中断**；`rollout restart` 会重建 Pod，虽然 2 副本能顶住，但有几百毫秒抖动，且新 Pod 起不来就直接全站 502。

> 前提：配置是**挂载进 Pod 的**（ConfigMap/Secret 卷）。如果新 conf 只 `cp` 进了 Pod 而没进 ConfigMap，Pod 一重建就丢。**正确做法是改 Git 里的清单 + 更新 ConfigMap，再 reload**。

### 第 4 步：DNS + 证书（两处都要）

```bash
# DNS：CoreDNS 的 corp.hosts 加一行
kubectl -n kube-system get cm coredns -o yaml | grep -A25 'corp.local'

# 证书 SAN 检查
kubectl -n gateway get secret gateway-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -text | grep -A3 'Alternative'
```

**判据**：SAN 里有 `DNS:demo.corp.local`。没有就临时用 `-k` 绕过，正式使用必须重签证书。

### 第 5 步：验收

```bash
curl -sk -o /dev/null -w '%{http_code}\n' https://demo.corp.local          # 期望 200/302
curl -sk -o /dev/null -w '%{http_code}\n' https://jenkins.corp.local       # 老站点不能被搞坏
```

**两条都要测**：新站点通 + 老站点没坏，才算完成。只测新的，等于没测。

## 3. 日常任务

### 任务 A：查某个站点转发到哪

```bash
kubectl -n gateway exec deploy/gateway -- nginx -T 2>/dev/null | awk '/server_name demo.corp.local/,/^}/' | grep -E 'server_name|proxy_pass'
```

### 任务 B：某个站点 502，三步确认责任方

```bash
# ① gateway 认为的后端是谁
kubectl -n gateway exec deploy/gateway -- nginx -T 2>/dev/null | grep -A2 'server_name demo.corp.local' | grep proxy_pass

# ② 从 gateway Pod 里直接打后端
kubectl -n gateway exec deploy/gateway -- wget -qS -O /dev/null http://web.demo-app.svc.cluster.local:80 2>&1 | head -3

# ③ 后端自己的 Pod 活着吗
kubectl -n demo-app get pod,svc
```

**判读**：② 通 → 问题在应用（看应用日志）；② 不通 → 问题在 Service/网络；③ 没 Pod → 应用挂了。

### 任务 C：临时给某站点加 Basic Auth

```bash
# 生成 htpasswd（在宿主机，不要在 Pod 里装工具）
htpasswd -nb monitoring '<密码>' > /tmp/auth
kubectl -n gateway create secret generic demo-auth --from-file=.htpasswd=/tmp/auth --dry-run=client -o yaml | kubectl apply -f -
```

然后在 conf 的 `location` 里加：

```nginx
auth_basic           "restricted";
auth_basic_user_file /etc/nginx/auth/demo.htpasswd;
```

再走一遍「拷 → `nginx -t` → `reload`」。

### 任务 D：换证书

```bash
# ① 新证书就位（放 Secret，不要放镜像里）
kubectl -n gateway create secret tls gateway-tls --cert=fullchain.pem --key=privkey.pem --dry-run=client -o yaml | kubectl apply -f -

# ② nginx 不会自动重读 secret，必须 reload
kubectl -n gateway exec deploy/gateway -- nginx -s reload

# ③ 验证有效期
echo | openssl s_client -connect 192.168.200.210:443 -servername jenkins.corp.local 2>/dev/null | openssl x509 -noout -dates -subject
```

**注意**：Secret 挂载有延迟（kubelet 同步周期约 1 分钟），`apply` 完先等 60 秒再 `reload`，否则 reload 读到的还是旧文件。

### 任务 E：看谁在打你的站点（访问日志）

```bash
kubectl -n gateway exec deploy/gateway -- tail -100 /var/log/nginx/demo.access.log
# 统计 top IP
kubectl -n gateway exec deploy/gateway -- sh -c "awk '{print \$1}' /var/log/nginx/demo.access.log | sort | uniq -c | sort -rn | head"
```

### 任务 F：gateway 真的挂了怎么救（保命流程）

```bash
# ① 先看是不是配置问题（最常见）
kubectl -n gateway logs deploy/gateway --tail=50
#   有 "emerg" / "cannot load certificate" → 配置/证书坏了

# ② 回退到上一个可用版本
kubectl -n gateway rollout undo deploy/gateway
kubectl -n gateway rollout status deploy/gateway --timeout=120s

# ③ 还不行就临时用单副本最小配置
kubectl -n gateway get cm gateway-conf -o yaml > /tmp/cm-backup.yaml   # 先备份当前（坏的也行）
```

**救火优先级**：先恢复服务，再查根因。rollback 比 debug 快 10 倍。

## 4. 权限与角色

| 谁 | 能做什么 |
|---|---|
| root | 全部 |
| 应用负责人 | 只能提交自己站点的 conf（走 Git PR） |
| Basic Auth 用户 | 只是「能访问页面」，没有任何运维权限 |

## 5. 三条红线

1. **`nginx -t` 失败绝不 reload，更不 restart**。
   语法错时 `reload` 会失败但旧进程继续跑（看起来没事），于是你以为改完了；一旦 Pod 重建就再也起不来。**报错必须先改对**。

2. **不要在业务高峰改 20 个站点共用的东西**（证书、`ssl_protocols`、全局 `http` 块）。
   这类改动影响面是全站，不是单个站点。真要改，先在 `demo` 站点验证。

3. **不要直接 `kubectl edit` 运行中的 ConfigMap 然后忘记回写 Git**。
   Pod 一重建，改动就消失，表现为「上次明明改好了，今天又坏了」。

## 6. 我卡住了去哪查

| 卡在哪 | 去哪 |
|---|---|
| 上不了手、不懂流量怎么走 | [`06-runbook/流量走向与故障排查.md`](../06-runbook/流量走向与故障排查.md) |
| 证书/域名规划 | [`08-design/访问层与证书.md`](../08-design/访问层与证书.md) |
| DNS 不解析 | [`../../10-平台基础/network/03-usage/network-使用手册.md`](../../../10-平台基础/network/03-usage/network-使用手册.md) |
| 后端应用本身不通 | 该产品自己的 `06-runbook/` |
