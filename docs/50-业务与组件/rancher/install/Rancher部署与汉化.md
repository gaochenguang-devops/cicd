---
title: Rancher 部署与汉化
service: rancher
type: install
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-12
---

# Rancher 部署与汉化

> 环境：单节点 K8s `v1.32.13`（`pxe-boot-test-1` / `192.168.200.12`，16C / 31GiB，Rocky Linux 10.2）
> 结果：**Rancher v2.13.3** 部署在 `cattle-system`，对外入口 **`https://rancher.corp.local`**（走 `gateway` 命名空间的 nginx 反代，VIP `192.168.200.210`），界面完整本地化（不依赖公网 CDN），语言为简体中文
> 脚本：`scripts/rancher/250-rancher-install.sh`、`scripts/rancher/251-rancher-localize.sh`、`scripts/gateway/544-add-rancher-vhost.py`、`scripts/gateway/545-rancher-domain.sh`

---

## 一、版本选型：为什么是 2.13.3

Rancher 对 K8s 小版本卡得很死，**装错大版本会直接不兼容**。查支持矩阵后只剩一条线：

| Rancher | 支持的 K8s | 本集群 1.32.13 |
|---|---|---|
| 2.13.x | 1.32 – 1.34 | ✅ 唯一可用 |
| 2.14.x | 1.33 – 1.34（**移除 1.32**） | ❌ |
| 2.15.x | 1.34 – 1.36 | ❌ |
| 2.16.x | 1.35 – 1.37 | ❌ |

所以锁定 2.13 线。`rancher-stable` 仓库里能拉到的最新 2.13 是 **2.13.3**（2.13.7 / 2.13.11 在该 repo 返回空）。

```bash
helm repo add rancher-stable https://releases.rancher.com/server-charts/stable
helm search repo rancher-stable/rancher --versions | head -8
```

---

## 二、前置依赖

### 2.1 Helm 必须 ≥ 3.18

Rancher 2.12+ 的 chart 用了新版模板语法，**Helm 3.16 直接报错**。本机原为 3.16.4，升级到 3.19.0：

```bash
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 \
  | bash -s -- --version v3.19.0
helm version --short   # 预期: v3.19.0+...
```

### 2.2 ingress-nginx 与 cert-manager（可选）

集群原本没有 Ingress Controller 和 cert-manager，都装上了，供后续其它服务使用：

```bash
# ingress-nginx 4.15.1，NodePort 30780/30443
# 注意：宿主机 80 端口被 nginx 占用，不能走 hostPort，必须 NodePort
helm install ingress-nginx ingress-nginx/ingress-nginx -n ingress-nginx --create-namespace \
  --version 4.15.1 \
  --set controller.service.type=NodePort \
  --set controller.service.nodePorts.http=30780 \
  --set controller.service.nodePorts.https=30443 \
  --set controller.ingressClassResource.default=true \
  --set controller.resources.requests.cpu=100m \
  --set controller.resources.requests.memory=128Mi

# cert-manager v1.21.3
helm install cert-manager jetstack/cert-manager -n cert-manager --create-namespace \
  --version v1.21.3 --set crds.enabled=true
```

> **但这套 Ingress 最终没用在 Rancher 上**，原因见下面第 3.2 节。

---

## 三、安装 Rancher

### 3.1 为什么走 NodePort 而不是 Ingress

内网 DNS 有通配劫持：

```
192.168.200.12.sslip.io  → 28.0.0.186   ← 假地址
rancher.corp.local       → 28.0.0.187   ← 假地址
```

所有"造个域名指向本机"的方案全部失效。而 **Rancher 的 Ingress host 不能用 IP**（K8s 原生校验）：

```
Ingress.networking.k8s.io "rancher" is invalid:
spec.rules[0].host: Invalid value: "192.168.200.12": must be a DNS name, not an IP address
```

→ 结论：绕过 Ingress，直接 NodePort。

> **后续**：后来改用 `gateway` 命名空间里那台 nginx 反代做七层入口，域名就通了——因为那台 nginx 的 `server_name` 只按 HTTP 请求头里的 `Host` 匹配，不依赖 DNS 解析；DNS 只影响客户端能不能找到 `192.168.200.210`，用 hosts 一行就能解决。详见第六节。

### 3.2 踩过的四个坑（按发生顺序）

**坑 1：Ingress host 不能用 IP**
```
Invalid value: "192.168.200.12": must be a DNS name, not an IP address
```
用 `--set ingress.enabled=false` 关掉 Ingress。注意此时 Pod 已经起来了、release 变成 `failed`，需要先清理：
```bash
helm -n cattle-system uninstall rancher --no-hooks
```

**坑 2：`disableHTTP=true` 必须同时给 `ingress.servicePort=443`**

即使 `ingress.enabled=false`，chart 的 values.schema.json 仍会校验：
```
at '/ingress/servicePort': value must be 443
```
这是最容易卡住的一步——错误信息看起来和 Ingress 无关，实际上 schema 不看 `enabled`。

**坑 3：`helm install` 成功不代表参数对**

装完必须确认 `server-url` 带端口，否则首次登录向导会跳到一个不带 32118 的地址。

**坑 4：`server-url` 有写保护**

`PUT /v3/settings/server-url` 返回 `MethodNotAllow`，`PATCH` 也不行。CRD 能改但会被 `CATTLE_SERVER_URL` 环境变量覆盖回去。**只能改 Deployment 的 env**：

```bash
kubectl -n cattle-system patch deploy rancher --type=strategic -p '{
  "spec":{"template":{"spec":{"containers":[
    {"name":"rancher","env":[{"name":"CATTLE_SERVER_URL","value":"https://192.168.200.12:32118"}]}
  ]}}}'
```

### 3.3 最终可用参数

```bash
helm install rancher rancher-stable/rancher \
  --version 2.13.3 \
  --namespace cattle-system --create-namespace \
  --set hostname=192.168.200.12 \
  --set replicas=1 \
  --set ingress.enabled=false \
  --set ingress.servicePort=443 \
  --set service.type=NodePort \
  --set service.disableHTTP=true \
  --set tls=ingress \
  --set bootstrapPassword='${RANCHER_ADMIN_PASS}' \
  --set extraEnv[0].name=CATTLE_SERVER_URL \
  --set extraEnv[0].value=https://192.168.200.12:32118 \
  --set resources.requests.cpu=200m \
  --set resources.requests.memory=512Mi \
  --set resources.limits.memory=2Gi
```

| 参数 | 为什么 |
|---|---|
| `ingress.enabled=false` | host 不能是 IP |
| `ingress.servicePort=443` | **schema 强制**，即使 ingress 禁用 |
| `service.disableHTTP=true` | 只开 HTTPS，Rancher 本身强制 TLS |
| `tls=ingress` | 复用 Rancher 内置 dynamiclistener 自签证书，不依赖 cert-manager |
| `CATTLE_SERVER_URL` 带端口 | 否则向导跳转丢失端口 |

### 3.4 实测结果

```
$ helm -n cattle-system list
NAME     NAMESPACE      REVISION  STATUS    CHART           APP VERSION
rancher  cattle-system  1         deployed  rancher-2.13.3  v2.13.3

$ kubectl -n cattle-system get pods -l app=rancher
rancher-5599dd79fb-lttkf   1/1   Running

$ kubectl -n cattle-system top pod -l app=rancher
NAME                        CPU(cores)   MEMORY(bytes)
rancher-5599dd79fb-lttkf    12m          596Mi

$ kubectl -n cattle-system get svc rancher
rancher   NodePort   10.106.240.79   <none>   443:32118/TCP
```

访问 `https://192.168.200.12:32118`，账号 `admin` / `${RANCHER_ADMIN_PASS}`，证书自签需点"继续访问"。

---

## 四、Dashboard 本地化（这一步最关键）

### 4.1 问题：Rancher 2.13 的 UI 在公网上

Rancher 从 2.12 起把 Dashboard 从镜像里拆出去，改为运行时从 CDN 拉：

```bash
$ curl -sk .../v3/settings/ui-dashboard-index
https://releases.rancher.com/dashboard/release-2.13/index.html
```

**后果**：服务器能出网 ≠ 浏览器能出网。纯内网办公机的浏览器打不开 `releases.rancher.com`，页面会停在转圈上——HTML 外壳出来了，JS 拉不下来，看起来像"装坏了"。

镜像里其实有翻译文件（`/usr/share/rancher/ui/translations/zh-hans.json`，365 KB），唯独没有 UI 本体。

### 4.2 方案：把 Dashboard 挂进 Rancher 容器

先否掉两个直觉做法：

| 方案 | 为什么不行 |
|---|---|
| 另起 nginx 用 `http://IP:8080` 提供 | Rancher 页面是 HTTPS，浏览器按**混合内容**直接拦截 |
| 另起 nginx 用 `https://IP:8443` 提供 | Dashboard 的 API 走相对路径 `/v3`，换端口就打到 8443 上，全部 404 |

唯一可行的路径：**让 Rancher 自己在 32118 上把静态文件吐出来**，保证同源。

Rancher 容器的静态根是 `/usr/share/rancher/ui/`，且只放行 `/assets/`、`/translations/` 等白名单前缀。所以把文件挂到：

```
/usr/share/rancher/ui/assets/local-dashboard/
```

对应 URL：`https://IP:32118/assets/local-dashboard/...`

### 4.3 需要下载什么

整套资源 = **331 个文件 / 14 MB**：

| 类别 | 数量 | 说明 |
|---|---|---|
| 主包 | 2 | `index.html` 引用的 `chunk-vendors.*.js`（2.3M）+ `index.*.js`（4.3M） |
| 按需分包 | 155 | 从主包的 webpack 映射里解析出来，含 `zh-hans-yaml`（240 KB，中文 YAML 编辑器文案） |
| 字体 | 20 | icons 图标字体 + suse/lato/poppins |
| 图片 | 151 | 各厂商 logo、界面插图 |

分包文件名规则（从主包 JS 里解析）：
```js
.u = e => "js/" + ({9018:"zh-hans-yaml", ...}[e] || e) + "." + {9018:"62e07e3d", ...}[e] + ".js"
```

### 4.4 三个必须改的地方

**① `index.html` 的绝对 URL → 相对路径**

原本写死 `https://releases.rancher.com/dashboard/release-2.13/js/xxx.js`，改成 `./js/xxx.js`。

**② 主包的 `publicPath` 必须改**

```js
// 改前
.p="https://releases.rancher.com/dashboard/release-2.13/"
// 改后
.p="/assets/local-dashboard/"
```
不改的话，点击某个功能时懒加载的 chunk 还是会去公网拉。

**③ 文件名换成 `ui.html`**

Rancher 对 `index.html` 有目录重定向：
```
GET /assets/local-dashboard/index.html  →  301  location: ./
```
换成 `ui.html` 后直接 200。

### 4.5 挂载（hostPath，Pod 重启不丢）

```bash
# 1) 落地到宿主机
mkdir -p /opt/rancher-ui
# ... 把 331 个文件放进去 ...

# 2) 挂进 Rancher Pod
kubectl -n cattle-system patch deploy rancher --type=strategic -p '{
  "spec":{"template":{"spec":{
    "volumes":[{"name":"local-dashboard","hostPath":{"path":"/opt/rancher-ui","type":"Directory"}}],
    "containers":[{"name":"rancher","volumeMounts":[
      {"name":"local-dashboard","mountPath":"/usr/share/rancher/ui/assets/local-dashboard","readOnly":true}
    ]}]
  }}}}'

# 3) 切换入口
curl -sk -X PUT -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  https://127.0.0.1:32118/v3/settings/ui-dashboard-index \
  -d '{"value":"https://192.168.200.12:32118/assets/local-dashboard/ui.html"}'
```

> ⚠️ **`helm upgrade` 会丢掉这个挂载补丁**（chart 的 Pod 模板不含它）。升级后需要重新 patch 一次。

### 4.6 效果

浏览器只需访问 `192.168.200.12:32118`，不再碰任何公网域名。截图验证：登录页背景插画、图标字体、表单控件全部正常渲染。

---

## 五、汉化

### 5.1 先排除的三种误解

| 说法 | 实际情况 |
|---|---|
| "中文包没装，要自己汉化" | ❌ 不需要。Dashboard 只打包了 `en-us` 和 `zh-hans` 两种语言，代码里写死 `available:["en-us","zh-hans"]` |
| "镜像里那个 `zh-hans.js` 扫不到中文，说明包坏了" | ❌ 那个是 `IntlPolyfill.__addLocaleData()` 的**日期/数字本地化数据**（27167 字节），本来就不含 UI 文案。真文案在 `/usr/share/rancher/ui/translations/zh-hans.json`（365854 字节） |
| "中文浏览器打开就自动中文" | ❌ i18n 初始化只读 `prefs/get("locale")`，压根不看 `navigator.language` |

### 5.2 正确的汉化位置

Dashboard 的 i18n 初始化逻辑（压缩后源码）：

```js
init({state:e, commit:t, dispatch:a, rootGetters:s}){
  let o = s["prefs/get"]("locale");       // ← 只从用户偏好拿
  const r = !!e.available.find(x => x === o);
  return o && r || (o = e.default),        // 没设置 → 回落 en-us
    a("switchTo", o)
}
```

`prefs` 是**服务端偏好**（`prefs/loadServer`），存在 `userpreference` 资源里。所以正确写法：

```bash
# 1. 取 admin 的 userId
curl -sk -H "Authorization: Bearer $TOKEN" \
  https://127.0.0.1:32118/v3/users?username=admin
# → id: user-4ldtv

# 2. 写语言偏好
curl -sk -X PUT -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  https://127.0.0.1:32118/v1/userpreferences/user-4ldtv \
  -d '{"data":{"locale":"zh-hans"}}'
# → {"id":"user-4ldtv","type":"userpreference","data":{"locale":"zh-hans"},...}

# 3. 回读确认
curl -sk -H "Authorization: Bearer $TOKEN" \
  https://127.0.0.1:32118/v1/userpreferences/user-4ldtv
# → "data":{"locale":"zh-hans"}
```

**效果**：`admin` 在任何浏览器、任何机器登录后都是简体中文，不依赖浏览器语言、不依赖缓存。

### 5.3 试过但走不通的写法

| 尝试 | 返回 |
|---|---|
| `PUT /v3/users/user-4ldtv` `{"language":"zh-hans"}` | 返回 200 但 `language` 仍为空——**user 对象根本没有 `language` 字段** |
| `PATCH /v3/users/admin` | `MethodNotAllow` |
| `PUT /v3/users/admin` | `NotFound`（id 是 `user-4ldtv` 而非 `admin`） |
| `kubectl patch users.management.cattle.io admin` | `NotFound`（对象名是 `user-4ldtv`） |
| `PATCH /v1/userpreferences/user-4ldtv` | `PermissionDenied`，只能用 PUT |

### 5.4 登录页为什么还是英文

登录页没有用户身份，读不到任何人的 `userpreference`，源码里 `default: "en-us"`，所以**登录页固定英文**。这是设计如此，不是汉化失败。

登录页左下角有语言切换器（只有 `English` 和 `简体中文` 两项），想临时改也可以点它，但那只写当前浏览器的本地偏好。

---

## 六、域名访问：走 gateway 反代

### 6.1 为什么必须换域名

`https://192.168.200.12:32118` 能用，但会带出三个实际问题：

1. **Rancher 的 `server-url` 就是这个地址** —— 向导里让 agent 执行的注册命令、导入集群的 manifest、邮件里的链接，全都硬编码着 `192.168.200.12:32118`。换机器换 IP 就得全部重来。
2. **端口号没法统一** —— 其它 14 个组件都是 `xxx.corp.local` 的 443，只有 Rancher 挂个高位 NodePort。
3. **证书是 dynamiclistener 自签的 `CN=dynamic`** —— 浏览器必报警，而且这张证书跟内网其它站点的证书链完全两套。

集群里已有一套统一入口：`gateway` 命名空间的 nginx 反代（VIP `192.168.200.210`，443 端口，`gateway-tls` 通配符证书覆盖 `*.corp.local`）。把 Rancher 挂上去，域名、证书、端口一次性对齐。

### 6.2 gateway 是什么，不是什么

**是**：一个静态配置的 nginx 1.27-alpine（`Deployment gateway` 2 副本），Service 类型 LoadBalancer，`EXTERNAL-IP = 192.168.200.210`（MetalLB `corp-pool` 分配）。

**不是**：Istio / Envoy Gateway。集群里 Istio 1.31.5 确实在（`istio-ingressgateway` 占 `192.168.200.200`），但那是另一条链路。**Rancher 走的是 gateway，跟 Istio 无关**，不要去找 Gateway/VirtualService。

配置全在一个 ConfigMap 里：

```bash
kubectl -n gateway get cm gateway-nginx-conf -o jsonpath='{.data.nginx\.conf}' | less
```

挂载方式决定了后面所有的坑：

| 挂的是什么 | 挂到哪 | 更新行为 |
|---|---|---|
| ConfigMap `gateway-nginx-conf` 的 `nginx.conf` 键（**subPath**） | `/etc/nginx/nginx.conf` | ❌ **永不热更新** |
| Secret `gateway-tls`（目录挂载） | `/etc/nginx/tls/` | ✅ 自动更新 |
| Secret `gateway-basic-auth`（目录挂载） | `/etc/nginx/auth/htpasswd` | ✅ 自动更新 |

### 6.3 加 server 块：与其它 14 个站点的三点差异

在 `# 未匹配的域名` 注释之前插一段。**写法必须对齐现有风格**（`set $backend` 写 ClusterIP，不写 Service 域名）：

```nginx
# Rancher 管理面
server {
    listen 443 ssl;
    server_name rancher.corp.local;
    ssl_certificate     /etc/nginx/tls/tls.crt;
    ssl_certificate_key /etc/nginx/tls/tls.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:SSL:10m;
    set $backend 10.106.240.79:443;   # svc rancher.cattle-system:443  (https)
    proxy_ssl_server_name on;         # 必须：Rancher 按 SNI 决定返回哪张证书
    proxy_ssl_verify      off;        # 后端为 dynamiclistener 自签，无法用内部 CA 校验
    proxy_read_timeout    600s;       # /v3/subscribe 长连接
    proxy_send_timeout    600s;
    location = /healthz { access_log off; return 200 "ok\n"; }
    location / { proxy_pass https://$backend; }
}
```

三点差异，每条都对应一个具体的失败现象：

| 差异 | 不加会怎样 |
|---|---|
| `proxy_pass https://` 而不是 `http://` | Rancher 开了 `service.disableHTTP=true`，后端只讲 TLS，走 http 直接 502 |
| `proxy_ssl_server_name on` | 不发 SNI，Rancher 的 dynamiclistener 不知道该返回哪张证书，握手异常 |
| `proxy_ssl_verify off` | 后端证书是自签 `CN=dynamic`，用内部 CA 校验必定失败 → 502 |

**后端为什么写 ClusterIP 而不是 `rancher.cattle-system.svc`**：这是整个网关的既定约定，注释里已写明——静态 upstream 在 nginx 启动期做 DNS 解析，解析不到就 `[emerg]` 直接退出；改用 `resolver` + 变量做运行时解析，这个环境的 DNS 又被主机侧代理污染（返回 `198.18.0.x` 假地址），结果一样是 502。

`proxy_read_timeout 600s` 不是凑数：`/v3/subscribe` 是长轮询，默认 60s 会被 nginx 掐断，现象是 UI 里集群/节点状态"转圈不动、不刷新"。

### 6.4 最大的坑：subPath 挂载不热更新

改完 ConfigMap 后 `kubectl apply` 显示 `configured`，Pod 内 `nginx -t` 也是 ok，`nginx -s reload` 也返回成功——**但一点都不生效**。

实测：ConfigMap 已从 11570 字节变成 12719 字节，Pod 内 `/etc/nginx/nginx.conf` 连续 18 次、90 秒里一直还是 **11570 字节**。

原因是 Kubernetes 的已知行为：**`subPath` 挂载的 ConfigMap/Secret 不会随对象更新而刷新进程视图**（kubelet 只更新卷目录，不重建 subPath 的 bind mount）。所以：

```bash
# ❌ 无效（reload 只是把旧配置再加载一遍）
kubectl -n gateway exec <pod> -- nginx -s reload

# ✅ 唯一有效做法：重建 Pod
kubectl -n gateway rollout restart deploy/gateway
kubectl -n gateway rollout status deploy/gateway --timeout=180s

# 确认：新 Pod 内配置字节数应该等于 ConfigMap 的字节数
for p in $(kubectl -n gateway get pods -l app=gateway -o jsonpath='{.items[*].metadata.name}'); do
  echo "$p $(kubectl -n gateway exec $p -- stat -c%s /etc/nginx/nginx.conf)"
done
```

**容易误判的一个细节**：验证时 `https://rancher.corp.local/healthz` 返回 **200**，看起来像是成功了，其实不是——`default_server` 里也有 `/healthz`（返回 421 的那个兜底段）。真正的判据是根路径 `/`：

```
/                     -> 421  ← 说明落到了 default_server，新段没生效
/                     -> 200  ← 新段生效
```

滚动重启对其它 14 个站点影响极小（2 副本逐台替换，Service 始终有可用后端），但**确实会有 1~2 秒的重连**，做变更时别在业务高峰。

### 6.5 Rancher 自身也要改两处

反代通了不等于完事。Rancher 内部还记着旧地址，不改会出现：向导里的 agent 注册命令仍带 `192.168.200.12:32118`、绝对链接跳回 IP、从域名打开后 Dashboard 静态包从旧 origin 加载导致登录后白屏。

**第一处：`server-url` —— 只能改 Deployment 的 env**

```bash
# ❌ 这两条都会返回 MethodNotAllow，这个 setting 有写保护
curl -X PUT  .../v3/settings/server-url -d '{"value":"https://rancher.corp.local"}'
curl -X PATCH .../v3/settings/server-url

# ✅ 改 env（env 优先级高于 CRD 里的值）
kubectl -n cattle-system patch deploy rancher --type=strategic -p '{
  "spec":{"template":{"spec":{"containers":[
    {"name":"rancher","env":[{"name":"CATTLE_SERVER_URL","value":"https://rancher.corp.local"}]}
  ]}}}
}'
kubectl -n cattle-system rollout status deploy/rancher --timeout=300s
```

用 `--type=strategic` 而不是 `merge` 很重要：strategic 按 `name` 合并 env 列表、按 `mountPath` 合并 volumeMounts，**不会冲掉 Dashboard 的 hostPath 挂载**（用 merge 会整段替换 containers，挂载丢失 → UI 又白屏）。

**第二处：`ui-dashboard-index` —— 这个可以走 API**

```bash
TOKEN=$(curl -sk -X POST https://rancher.corp.local/v3-public/localProviders/local?action=login \
  -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"${RANCHER_ADMIN_PASS}","responseType":"json"}' \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])')

curl -sk -X PUT https://rancher.corp.local/v3/settings/ui-dashboard-index \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"value":"https://rancher.corp.local/assets/local-dashboard/ui.html"}'
```

改完 Rancher 会用新 hostname 重签 dynamiclistener 证书，SAN 里会多出 `DNS:rancher.corp.local`：

```
subject=O=dynamic, CN=dynamic
issuer=O=dynamiclistener-org, CN=dynamiclistener-ca@...
X509v3 Subject Alternative Name:
    DNS:rancher.corp.local, IP Address:10.106.240.79, ..., IP Address:192.168.200.12
```

nginx 侧是 `proxy_ssl_verify off`，证书怎么变都不影响转发。

### 6.6 客户端侧：hosts 与内网 CA

**hosts 是必须的**。`rancher.corp.local` 在公网 DNS 里能查到，但解析到 `28.0.0.187` 这种假地址（DNS 污染）。所以每台要访问的机器都得写 hosts：

```
# Windows: C:\Windows\System32\drivers\etc\hosts
# Linux:   /etc/hosts
192.168.200.210 rancher.corp.local
```

服务器上其它域名（现共 18 个）靠已有的三行 `192.168.200.210 ...` 覆盖，新增域名一定要记得补。

**CA 要导入，否则浏览器报警**。`gateway-tls` 由内网 `CORP Internal CA` 签发（有效期 2026-11-27 → 2029-03-01，SAN 含 `DNS:*.corp.local`，**通配符已覆盖** `rancher.corp.local`，不用另签证书）。CA 文件在服务器 `/root/gateway-tls/ca.crt`，项目根目录也已存了一份 `corp-ca.crt`（sha256 前 16 位 `DC181891C0EF0FE9`，与服务器一致）：

```powershell
# Windows：导入"受信任的根证书颁发机构"（需管理员）
Import-Certificate -FilePath .\corp-ca.crt -CertStoreLocation Cert:\LocalMachine\Root
```

导入后 Chrome 不再弹证书警告。命令行验证时注意：`curl`（Windows 的 schannel 实现）默认强制吊销检查，内网 CA 没有可用的 CRL 分发点，会报：

```
curl: (35) schannel: ... CRYPT_E_NO_REVOCATION_CHECK (0x80092012)
```

这是**吊销检查失败，不是信任链失败**。加 `--ssl-no-revoke` 就正常：

```bash
curl --ssl-no-revoke -o /dev/null -w '%{http_code}\n' https://rancher.corp.local/   # 200
```

### 6.7 实测结果

```
网关 Pod（重建后）：gateway-85b8444b76-8vb85  1/1 Running
                    gateway-85b8444b76-kcfh2  1/1 Running
Pod 内配置：        12719 字节（= ConfigMap 字节数，确认生效）
server 块总数：     17 -> 18

rancher.corp.local/                              200
rancher.corp.local/assets/local-dashboard/ui.html 200
rancher.corp.local/js/index.722aab92.js          200
rancher.corp.local/translations/zh-hans.json     200
rancher.corp.local/v3-public/localProviders/local 200

server-url         = https://rancher.corp.local
ui-dashboard-index = https://rancher.corp.local/assets/local-dashboard/ui.html
CATTLE_SERVER_URL  = https://rancher.corp.local
admin locale       = {"locale":"zh-hans"}（汉化保留）
GET /v3/clusters   = local / state=active / v1.32.13
fleet-agent        = 1/1 Running

回归（其它站点，改动前后一致）：
gitlab 302  harbor 200  sonar 200  artifactory 200  argocd 200
keycloak 302  ldapadmin 200  prometheus 401  alertmanager 401
thanos 401  grafana 302  openproject 302  nexus 200  jenkins 403
```

`341/401/403/302` 都是正常的鉴权跳转，不是故障。

**两个已知的"僵尸"配置**：`podinfo.corp.local` 与 `webapp.corp.local` 返回 502，是因为这两个演示应用的 Pod/Service/Endpoint 已经被清掉了，nginx 里的 server 块还在。与本轮改动无关，想清掉就把这两段从 ConfigMap 删掉再 `rollout restart`（同样注意 6.4 的坑）。

---

## 七、验收清单

| # | 检查项 | 命令 | 实测输出 |
|---|---|---|---|
| 1 | Helm release | `helm -n cattle-system list` | `deployed` / `rancher-2.13.3` |
| 2 | Pod | `kubectl -n cattle-system get pods -l app=rancher` | `1/1 Running` |
| 3 | 内存占用 | `kubectl -n cattle-system top pod -l app=rancher` | `12m / 596Mi` |
| 4 | 对外入口（域名） | `curl -sk -o /dev/null -w '%{http_code}' https://rancher.corp.local/` | `200` |
| 5 | 内部入口（备用） | `kubectl -n cattle-system get svc rancher` | `443:32118/TCP` |
| 6 | 版本 | `GET /v3/settings/server-version` | `v2.13.3` |
| 7 | server-url | `GET /v3/settings/server-url` | `https://rancher.corp.local` |
| 8 | Dashboard 入口 | `GET /v3/settings/ui-dashboard-index` | `https://rancher.corp.local/assets/local-dashboard/ui.html` |
| 9 | UI 本体 | `curl -sk -o /dev/null -w '%{http_code}' .../assets/local-dashboard/ui.html` | `200` |
| 10 | 主包 | `curl -sk .../js/index.*.js \| wc -c` | `4417677` |
| 11 | 图标字体 | `curl -sk -o /dev/null -w '%{http_code}' .../fonts/icons.9b992cb9.woff` | `200` |
| 12 | 中文文案包 | `curl -sk .../translations/zh-hans.json \| wc -c` | `365854` |
| 13 | 语言偏好 | `GET /v1/userpreferences/user-4ldtv` | `{"locale":"zh-hans"}` |
| 14 | 接管集群 | `GET /v3/clusters` | `local / state=active / v1.32.13` |
| 15 | 全集群负载 | `kubectl get pods -A \| grep -c Running` | 76 Pod / requests 6.26 核 / 12.47 GiB |
| 16 | 网关 server 块 | `kubectl -n gateway get cm gateway-nginx-conf -o jsonpath='{.data.nginx\.conf}' \| grep -c 'server_name'` | `18` |
| 17 | 网关 Pod 配置已刷新 | `kubectl -n gateway exec <pod> -- stat -c%s /etc/nginx/nginx.conf` | `12719`（= ConfigMap 字节数） |
| 18 | 反代后端证书（SNI 生效） | `openssl s_client -connect 10.106.240.79:443 -servername rancher.corp.local` | `subject=CN=dynamic`，SAN 含 `DNS:rancher.corp.local` |
| 19 | CATTLE_SERVER_URL(env) | `kubectl -n cattle-system get deploy rancher -o jsonpath='{...env[?(@.name=="CATTLE_SERVER_URL")].value}'` | `https://rancher.corp.local` |
| 20 | 客户端 hosts | `getent hosts rancher.corp.local` | `192.168.200.210`（**不是** 28.0.0.187） |
| 21 | 其它站点未受影响 | 18 个域名逐个 curl | 200 / 302 / 401 / 403，无 421、无新增 502 |

---

## 八、坑清单（速查）

| 现象 | 原因 | 处理 |
|---|---|---|
| `must be a DNS name, not an IP address` | Ingress host 不能是 IP | `ingress.enabled=false` 走 NodePort |
| `at '/ingress/servicePort': value must be 443` | schema 校验不看 `ingress.enabled` | 必须加 `--set ingress.servicePort=443` |
| `helm install` 报模板错误 | Helm < 3.18 | 升级到 3.19.0 |
| release 变 `failed` 但 Pod 已建 | 安装中途失败 | `helm uninstall rancher --no-hooks` 后重装 |
| 页面一直转圈 / 白屏 | 浏览器访问不到 `releases.rancher.com` | 执行 `251-rancher-localize.sh localize` |
| `/assets/local-dashboard/index.html` 返回 301 | Rancher 对 `index.html` 做目录重定向 | 改用 `ui.html` |
| 点击某些功能后 404 | `publicPath` 仍指向 CDN | 改成 `/assets/local-dashboard/` |
| `PUT /v3/settings/server-url` → `MethodNotAllow` | 该 setting 有写保护 | 改 Deployment 的 `CATTLE_SERVER_URL` env |
| 中文浏览器打开仍是英文 | i18n 不读 `navigator.language` | 写 `userpreference.locale=zh-hans` |
| `PUT /v3/users/<id>` 写 `language` 无效 | user 对象无此字段 | 同上 |
| 升级后 UI 又白屏 | `helm upgrade` 冲掉了 hostPath 挂载 | 重新 patch 挂载 |
| 网关 ConfigMap 改了但完全不生效 | `nginx.conf` 是 **subPath** 挂载，subPath 永不热更新 | `kubectl -n gateway rollout restart deploy/gateway`，光 `nginx -s reload` 没用 |
| `https://rancher.corp.local/` 返回 421，但 `/healthz` 返回 200 | 请求落到 `default_server`（兜底段里也有 healthz），新 server 块没生效 | 以根路径 `/` 的返回码为准；确认 Pod 内配置字节数 == ConfigMap 字节数 |
| 浏览器打开域名报证书错误 | 内网 `CORP Internal CA` 不在客户端信任库 | 导出 `/root/gateway-tls/ca.crt`，`Import-Certificate -CertStoreLocation Cert:\LocalMachine\Root` |
| `curl` 报 `CRYPT_E_NO_REVOCATION_CHECK (0x80092012)` | schannel 强制吊销检查，内网 CA 无 CRL 分发点。**信任链其实是通的** | 加 `--ssl-no-revoke` |
| `rancher.corp.local` 解析到 `28.0.0.187` | 公网 DNS 污染 | 每台客户端写 hosts → `192.168.200.210` |
| patch Deployment 后 Dashboard 挂载丢了 | 用了 `--type=merge`，整段替换 `containers` | 改用 `--type=strategic`，按 name/mountPath 合并 |

---

## 九、日常运维

**升级 Rancher**
```bash
helm -n cattle-system upgrade rancher rancher-stable/rancher --version <新版本> --reuse-values
# ⚠️ 升级后必须重新 patch dashboard 挂载（见 4.5）
kubectl -n cattle-system rollout status deploy/rancher
```

**改访问端口（固定成易记端口）**
```bash
kubectl -n cattle-system patch svc rancher --type=merge \
  -p '{"spec":{"ports":[{"name":"https-internal","port":443,"nodePort":32443,"protocol":"TCP","targetPort":"https-internal"}]}}'
# 同步改 CATTLE_SERVER_URL 与 ui-dashboard-index
```

**改域名入口（换域名 / 重做一次）**

```bash
# 一条命令端到端：插网关配置 -> 重建网关 -> 改 server-url -> 改 dashboard-index -> 验证
bash 545-rancher-domain.sh apply

# 只做验证（只读，安全）
bash 545-rancher-domain.sh verify

# 回滚（把 server-url / dashboard-index 改回 IP:32118）
bash 545-rancher-domain.sh rollback
# 网关配置另外回滚：
#   kubectl apply -f /root/gateway-backup-*/nginx-conf.yaml
#   kubectl -n gateway rollout restart deploy/gateway
```

脚本位置 `scripts/gateway/544-add-rancher-vhost.py` + `545-rancher-domain.sh`，`544` 是幂等的（已有该 server 块就 skip）。

**换域名后要同步的三处外围**

```bash
# 1) 服务器 hosts
echo "192.168.200.210 rancher.corp.local" >> /etc/hosts
# 2) 所有客户端机器 hosts（否则公网 DNS 把它解析成 28.0.0.187）
# 3) 如果用 Rancher 管理下游集群，下游 agent 的注册命令里的地址要重新生成
#    （server-url 改了，集群详情页的 curl | kubectl apply 命令会自动跟着变）
```

**备份**
```bash
# Deployment 定义（含挂载补丁）
kubectl -n cattle-system get deploy rancher -o yaml > rancher-deploy-$(date +%F).yaml
# 本地 Dashboard 资源
tar czf rancher-ui-$(date +%F).tar.gz -C /opt rancher-ui
# etcd（Rancher 全部状态都在里面）
ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /root/backup/etcd-$(date +%F).db
```

**卸载**
```bash
helm -n cattle-system uninstall rancher --no-hooks
# CRD 会保留；彻底清理（危险）：
kubectl get crd | grep -E 'cattle.io|fleet.cattle.io|management.cattle.io' \
  | awk '{print $1}' | xargs -r kubectl delete crd
```

---

## 十、遗留说明

| 项 | 状态 |
|---|---|
| `ui-index`（旧版 Ember UI）仍指向 `releases.rancher.com/ui/release-2.13/index.html` | 当前 `ui-pl=rancher` / `ui-preferred=vue`，不会走旧 UI；如后续切旧 UI 需另做本地化 |
| `ui-dashboard-harvester-legacy-plugin` 指向外网 | Harvester 插件，未启用，无影响 |
| 未接 Keycloak SSO | Rancher 支持 OIDC/SAML/LDAP，如需要可复用现有 Keycloak |
| 未导入 `local` 之外的集群 | 当前仅纳管本地集群 |
| NodePort `32118` 仍然开放（双入口） | 域名是主入口，IP:32118 保留作应急直连；要关掉就把 Service 改 `ClusterIP`，但 `CATTLE_SERVER_URL` 得同时改回 |
| `podinfo.corp.local` / `webapp.corp.local` 返回 502 | 这两个演示应用的 Pod/Service 已清除，网关里还留着 server 块（僵尸配置）；不影响其它站点 |
