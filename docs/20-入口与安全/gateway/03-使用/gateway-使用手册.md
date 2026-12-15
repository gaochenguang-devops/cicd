---
title: gateway 使用手册
service: gateway
type: usage
env: [dev, test, prod]
version: 1.2.1
status: active
owner: Morning
updated: 2026-12-15
paths: manifests/gateway-api/
---

# gateway 使用手册

日常操作都是**加/改一条 HTTPRoute**，不需要重启任何进程。

## 1. 加一个新站点

以 `foo.corp.local` → `foo` 命名空间的 `foo-web:8080` 为例。

**第 1 步：确认证书已覆盖该域名**（不覆盖会握手失败，浏览器报证书错误）

```bash
kubectl -n gateway get secret gateway-tls -o jsonpath='{.data.tls\.crt}' | base64 -d \
  | openssl x509 -noout -text | grep -A1 'Subject Alternative Name' | tr ',' '\n' | grep -i foo
```

**第 2 步：写 HTTPRoute**（放到后端所在命名空间）

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: foo
  namespace: foo
  labels: { app.kubernetes.io/part-of: corp-entry }
spec:
  parentRefs: [{ name: corp, namespace: gateway, sectionName: https }]
  hostnames: ["foo.corp.local"]
  rules:
    - backendRefs: [{ name: foo-web, port: 8080 }]
```

```bash
kubectl apply -f foo-route.yaml
```

**第 3 步：看状态 + 验证**

```bash
kubectl -n foo get httproute foo \
  -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {end}{"\n"}'
# 必须是 Accepted=True ResolvedRefs=True

curl -k -o /dev/null -w '%{http_code}\n' --resolve foo.corp.local:443:192.168.200.210 https://foo.corp.local/
```

> 路由是热生效的，一般 5~15 秒内 Envoy 收到 xDS 更新。`parentRefs` 里**必须写 `sectionName: https`**，
> 否则该域名的 80 请求会被业务处理，而不是 301 跳转。

## 2. 改后端（换服务 / 换端口）

```bash
kubectl -n foo patch httproute foo --type=json \
  -p='[{"op":"replace","path":"/spec/rules/0/backendRefs","value":[{"name":"foo-web-v2","port":8080}]}]'
```

改完同样看 `ResolvedRefs=True`，再 curl 验证。

## 3. 给站点加认证（或去掉）

**加认证**：把 backendRef 改指向 `gateway/auth-proxy`，同时在 auth-proxy 里补一个 server 块。

```bash
# ① 在 manifests/gateway-api/20-auth-proxy.yaml 的 ConfigMap 里加 server 块
#    （照抄 prometheus 那段，只改域名、realm 和上游地址）
# ② 应用并重启 auth-proxy
kubectl apply -f manifests/gateway-api/20-auth-proxy.yaml
kubectl -n gateway rollout restart deploy/auth-proxy

# ③ 路由改指向 auth-proxy
#    跨 ns 必须写 namespace，且在 20-auth-proxy.yaml 的 ReferenceGrant.from 里补上该 ns
kubectl -n foo patch httproute foo --type=json \
  -p='[{"op":"replace","path":"/spec/rules/0/backendRefs","value":[{"name":"auth-proxy","namespace":"gateway","port":80}]}]'
```

**去认证**：把 backendRef 改回真实后端即可；auth-proxy 里的 server 块留着不碍事（没人引用）。

## 4. 改证书

证书是 `gateway/gateway-tls`，Gateway listener 直接引用，**换 Secret 内容即可，不用改 Gateway**。

```bash
kubectl -n gateway create secret tls gateway-tls \
  --cert=new.crt --key=new.key --dry-run=client -o yaml | kubectl apply -f -
# 验证（不用重启 pod，Envoy 通过 SDS 自动取新证书）
echo | openssl s_client -connect 192.168.200.210:443 -servername grafana.corp.local 2>/dev/null \
  | openssl x509 -noout -dates
```

## 5. 单站点打不开时，先做这三件事

```bash
# ① 路由挂上了吗
kubectl -n <ns> get httproute <name> -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {end}{"\n"}'

# ② 后端 Service 有端点吗
kubectl -n <ns> get endpoints <svc>

# ③ 绕过入口，直接打后端 ClusterIP
IP=$(kubectl -n <ns> get svc <svc> -o jsonpath='{.spec.clusterIP}')
kubectl -n <ns> run t --rm -i --restart=Never --image=curlimages/curl:8.10.1 -- \
  curl -s -o /dev/null -w '%{http_code}\n' http://$IP:<port>/
```

三步把问题锁在「路由 / 后端 / 网络」三者之一，再往下查见 `06-排障/流量走向与故障排查.md`。

## 6. 常用操作速查

| 想做什么 | 命令 |
|---|---|
| 看全部路由 | `kubectl get httproute -A` |
| 看 Gateway 状态 | `kubectl -n gateway get gateway corp -o yaml \| sed -n '/status:/,$p'` |
| 看 VIP 落在哪 | `kubectl -n gateway get svc corp-istio -o wide` |
| 19 站回归 | `bash scripts/gateway/551-verify-gateway-api.sh` |
| 重启入口 | `kubectl -n gateway rollout restart deploy/corp-istio` |
| 重启认证中间件 | `kubectl -n gateway rollout restart deploy/auth-proxy` |
| 回滚到 nginx | `bash scripts/gateway/552-rollback-gateway-api.sh` |
