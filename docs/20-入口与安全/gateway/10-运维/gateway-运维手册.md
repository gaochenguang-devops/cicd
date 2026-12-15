---
title: 网关运维手册
service: gateway
type: ops
env: [dev, test, prod]
version: 1.2.1
status: active
owner: Morning
updated: 2026-12-15
paths: manifests/gateway-api/, scripts/gateway/
---

# 网关运维手册

> **19 个 `*.corp.local` 全部从这一个入口进**（VIP `192.168.200.210`，实现在 `Gateway/corp`）。它是全站唯一的南北向入口，改错一次等于全站 404/502。所以这篇的重点不是"怎么改"，而是**改之前怎么校验、改之后怎么确认、坏的时候怎么 30 秒回退**。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| `Gateway/corp` + 19 条 `HTTPRoute` 的声明与发布 | 后端服务是否健康（下游各自手册） |
| `auth-proxy` 的 Basic Auth 账户与 realm | DNS 解析（`10-平台基础/network/`） |
| 证书装载与到期提醒 | VIP 分配（MetalLB 池） |
| 19 个域名的状态码基线 | 业务逻辑 |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 入口 Pod | `kubectl -n gateway get pod -l gateway.networking.k8s.io/gateway-name=corp` | `1/1 Running` | 非 Running 看事件 |
| 2 | Gateway 状态 | `kubectl -n gateway get gateway corp` | `PROGRAMMED=True` | 见 §5 |
| 3 | 路由全挂载 | `kubectl get httproute -A \| wc -l` | 20（19 业务 + 1 跳转） | 少了就是被删/未 apply |
| 4 | 路由无 ResolvedRefs=False | `kubectl get httproute -A -o jsonpath='{range .items[*]}{.metadata.name} {.status.parents[*].conditions[?(@.type=="ResolvedRefs")].status}{"\n"}{end}'` | 全 `True` | 见 §4 |
| 5 | auth-proxy | `kubectl -n gateway get deploy auth-proxy` | `2/2` | 1/2 看事件 |
| 6 | 19 站回归 | `bash scripts/gateway/551-verify-gateway-api.sh` | 无 `★`，退出码 0 | 单站失败看 §4 |
| 7 | 与仓库一致 | `kubectl diff -f manifests/gateway-api/31-routes-public.yaml` | 无输出 | 有人手改，回灌仓库 |
| 8 | 证书剩余 | `echo \| openssl s_client -connect 192.168.200.210:443 -servername gitlab.corp.local 2>/dev/null \| openssl x509 -noout -enddate` | 约 2029-03 | 见 §6 |

## 3. 变更的标准动作（三步入库）

**唯一源是仓库 `manifests/gateway-api/`**，不要直接 `kubectl edit` 线上资源。

```bash
# 1) 改仓库清单（本地）
vi manifests/gateway-api/31-routes-public.yaml

# 2) 看差异（应为你要的那几行）
kubectl diff -f manifests/gateway-api/31-routes-public.yaml

# 3) 发布 + 回归
bash scripts/gateway/550-apply-gateway-api.sh
GATEWAY_BASIC_PASS=__GATEWAY_BASIC_PASS__ bash scripts/gateway/551-verify-gateway-api.sh
```

**改 auth-proxy 才需要重启它**：

```bash
kubectl apply -f manifests/gateway-api/20-auth-proxy.yaml
kubectl -n gateway rollout restart deploy/auth-proxy
kubectl -n gateway rollout status deploy/auth-proxy --timeout=120s
```

**改 Gateway 的 listener（端口/证书/地址）属于有感知变更**：Envoy 会重建监听，建议避开业务高峰，并在变更后立刻跑 19 站回归。

## 4. 单站 5xx / 404 分流

```bash
# ① 路由挂上了吗
kubectl -n <ns> get httproute <name> -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status}/{.reason} {end}{"\n"}'

# ② 后端有端点吗
kubectl -n <ns> get ep <svc>

# ③ Envoy 侧有没有报错
kubectl -n gateway logs deploy/corp-istio --tail=50 | grep -Ei 'no healthy|upstream|reset'
```

| 状态码 | 判据 | 处理 |
| --- | --- | --- |
| 404 | 无该域名路由，或 `Accepted=False` | 补路由 / 修 parentRef |
| 500 | `ResolvedRefs=False` | 修 backendRef（name/port/namespace）或补 ReferenceGrant |
| 502 | `ep` 为空 | 修后端 Pod/探针/标签 |
| 401（本不该有） | 路由误指 auth-proxy | 改回真实后端 |
| 403 | 应用自身权限 | 不是入口问题 |

## 5. Gateway 异常

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `PROGRAMMED=False` | 没有 Envoy 准备好 / Service 未分配 IP | 看 `corp-istio` Pod 与 `svc/corp-istio` |
| `ACCEPTED=False` | `gatewayClassName` 不存在 | `kubectl get gatewayclass`，istiod 是否 Running |
| `ResolvedRefs=False`（Gateway 级） | 证书 Secret 不存在或非法 | `kubectl -n gateway get secret gateway-tls` |
| `svc/corp-istio` `<pending>` | MetalLB 无可用 IP 或 speaker 挂 | `kubectl -n metallb-system get pod`，池子剩余 |
| 入口 Pod CrashLoop | listener 配置非法（端口重复、协议错） | `kubectl -n gateway logs deploy/corp-istio --previous` |

**重建入口（不换 VIP）**：删 Gateway 会让 Istio 连 Service 一起删；`corp-istio` 的 VIP 由 annotation 指定的地址重新分配，一般能拿回同一个。稳妥做法是**不要删**，只 `kubectl apply` 修正。

## 6. 证书轮换

```bash
# 1) 先确认新证书覆盖全部 19 个域名
openssl x509 -in new.crt -noout -text | grep -A1 'Subject Alternative Name'

# 2) 直接替换 Secret（Gateway 引用不变，Envoy 通过 SDS 自动重载）
kubectl -n gateway create secret tls gateway-tls --cert=new.crt --key=new.key \
  --dry-run=client -o yaml | kubectl apply -f -

# 3) 验证（不需要重启任何 Pod）
echo | openssl s_client -connect 192.168.200.210:443 -servername prometheus.corp.local 2>/dev/null \
  | openssl x509 -noout -subject -dates
```

到期前 30 天做这件事。**轮换不重启、不断流**；但如果新证书 SAN 缺域名，该域名会立刻报证书错误，所以第 1 步不能省。

## 7. 回退到 nginx

一条命令：

```bash
bash scripts/gateway/552-rollback-gateway-api.sh
```

它会：Gateway 的 `addresses` 让出 210 → 旧 `svc/gateway` 改回 210 → `deploy/gateway` 从 0 扩到 2 → 校验 `server:` 头回到 `nginx`。
前提：旧 nginx 的 Deployment/Service/ConfigMap/Secret **都还在**（只是副本为 0），不要删。

## 8. 不要做的事

- **不要删 `gateway/gateway-tls`、`gateway/gateway-basic-auth`**：一个给 Gateway，一个给 auth-proxy，删了等于全站宕。
- **不要 `kubectl edit` 线上 HTTPRoute**：会与仓库脱钩，下次 apply 被覆盖或产生幽灵改动。
- **不要给业务 HTTPRoute 省略 `sectionName: https`**：会让该域名的 80 请求被业务处理，破坏统一 301。
- **不要在 auth-proxy 配置里写 `daemon off;`**：官方镜像 CMD 已带 `-g "daemon off;"`，重复会 `[emerg]` 退出。
- **不要用 httpGet 探 `/healthz` 探 auth-proxy**：kubelet 探针不带 Host 头，会命中 default_server 返回 404，必须用 `tcpSocket: 80`。
