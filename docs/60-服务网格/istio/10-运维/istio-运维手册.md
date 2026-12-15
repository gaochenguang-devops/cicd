---
title: Istio 运维手册
service: istio
type: ops
env: [dev, test, prod]
version: 1.31.5
status: active
owner: Morning
updated: 2026-12-15
paths: manifests/istio/
---

# Istio 运维手册

> 服务网格：`istiod`（控制面）+ `istio-ingressgateway`（VIP `192.168.200.200`）+ 各命名空间的 `istio-proxy` sidecar。当前 `dev-app` / `otel-demo` / `staging-app` 三个命名空间开了注入，mTLS 与流量治理已验证。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| istiod、ingressgateway、注入策略 | 业务代码（是否适配 sidecar） |
| mTLS 模式、PeerAuthentication | 网关路由（`gateway/`） |
| VirtualService / DestinationRule | 应用自己的业务路由 |
| sidecar 证书与版本 | Kiali 的看板内容 |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 控制面 | `kubectl -n istio-system get pod -l app=istiod` | 1/1 | 挂 = 新 sidecar 起不来，已有代理继续工作 |
| 2 | 网关 | `kubectl -n istio-system get pod -l app=istio-ingressgateway` | 1/1 | 挂了走 Istio 网关的流量全断 |
| 3 | 注入范围 | `kubectl get ns -l istio-injection=enabled` | 3 个（dev-app / otel-demo / staging-app） | 多了少了都要确认 |
| 4 | 代理版本 | `istioctl version` | client 与 control plane 一致（1.31.5） | 不一致说明升级只做了一半 |
| 5 | 代理同步 | `istioctl proxy-status` | 全部 `SYNCED` | `STALE` = 配置没下发 |
| 6 | mTLS | `istioctl authn tls-check <pod>.<ns>` | `STRICT` | PERMISSIVE 说明策略没生效 |
| 7 | 证书剩余 | `bash scripts/istio/806-check-certs.sh` | 全部 12~24 小时 | 掉到 6 小时以下 = 轮换停滞，见 `06-排障/证书轮换失效排查.md` |

## 3. 组件职责

| 组件 | 作用 | 挂了什么症状 |
| --- | --- | --- |
| `istiod` | 控制面：下发配置、签发证书 | 新 Pod 注入失败；已有代理继续按最后配置工作 |
| `istio-ingressgateway` | 南北向入口（VIP .200） | 走它的域名全断 |
| `istio-proxy`（sidecar） | 每个 Pod 的流量劫持 | 该 Pod 网络异常（但容器本身活着） |

## 4. 注入与排除

```bash
# 给命名空间开注入（对新建 Pod 生效）
kubectl label ns <ns> istio-injection=enabled --overwrite

# 关注入
kubectl label ns <ns> istio-injection-

# 单个 Pod 排除（在 Deployment 上加注解）
metadata:
  annotations:
    sidecar.istio.io/inject: "false"

# 开/关后必须重建 Pod 才生效
kubectl -n <ns> rollout restart deploy
```

## 5. 证书（最容易误判的告警）

| 项 | 值 | 说明 |
| --- | --- | --- |
| sidecar 证书 TTL | **24 小时** | Istio 默认，过半自动轮换 |
| 实际剩余 | 0.6 ~ 1 天 | 正常 |
| 告警阈值 | 必须用**秒级**（`< 3600`） | 用"小于 3 天"会**永远 firing** |

```bash
# 查某个代理的证书
istioctl proxy-config secret <pod> -n <ns> -o json | jq '.dynamicActiveSecrets[0].secret.tlsCertificate.certificateChain.inlineBytes' -r | base64 -d | openssl x509 -noout -dates
```

### 5.1 判断"轮换是否停滞"的唯一正确姿势

单看剩余时间会误判：`istio_agent_cert_expiry_seconds` 只反映时间，**不反映"能不能续"**。必须和 istiod 的签发计数配对看。

| sidecar 剩余 | istiod `citadel_server_csr_count` 近 1h 增量 | 结论 | 处置 |
| --- | --- | --- | --- |
| 12~24h | — | 正常 | 无需处理 |
| < 6h | **= 0** | sidecar 根本没在请求（SDS 连接半开） | 重建 Pod：`bash scripts/istio/807-rebuild-stalled-sidecars.sh` |
| < 6h | > 0 | 请求了但没签成 | 查 `kubectl -n istio-system logs deploy/istiod \| grep -i csr` |
| 全部同时衰减 | = 0 且 istiod 不健康 | 控制面问题 | 先修 istiod |

**典型触发场景是主机重启**：gRPC 长连接被粗暴切断后，xdsproxy 会重连（`proxy-status` 全 SYNCED），但 SDS 证书通道不会，于是出现"xDS 一切正常、证书却不再续期"。这时 sidecar 日志完全静默、指标照常刷新，极易被误判成"没问题"。

完整证据链、判据命令和踩坑记录见 [`06-排障/证书轮换失效排查.md`](../06-排障/证书轮换失效排查.md)。

**主机重启后的标准动作**：等 5 分钟集群稳定后跑 `bash scripts/istio/806-check-certs.sh`；发现异常立刻 `bash scripts/istio/807-rebuild-stalled-sidecars.sh 20`——阈值放宽到 20 小时，正好把"重启前创建、没重建过"的老 Pod 一网打尽，又不会误伤刚续期的。


## 6. 常用操作

```bash
# 分析配置问题（升级前必跑）
istioctl analyze -A

# 看某个 Pod 的 sidecar 配置
istioctl proxy-config cluster <pod> -n <ns>
istioctl proxy-config route <pod> -n <ns>

# 重启 istiod（不影响已有代理的数据面转发）
kubectl -n istio-system rollout restart deploy/istiod

# 升级（分步，先控制面后数据面）
istioctl upgrade
kubectl -n <ns> rollout restart deploy   # 逐个命名空间滚动
```

## 7. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| istiod | `kubectl -n istio-system logs deploy/istiod --tail=100` |
| 侧车日志 | `kubectl -n <ns> logs <pod> -c istio-proxy --tail=50` |
| 访问日志 | 侧车 stdout（默认关，需开 `meshConfig.accessLogFile`） |
| 指标 | Prometheus 抓 `istio_*`；看板「服务网格」 |
| 拓扑 | Kiali `https://kiali.corp.local`（Basic Auth） |

## 8. 容量与水位

| 项 | 当前 | 说明 |
| --- | --- | --- |
| 注入命名空间 | 3 | 全量注入会显著增加资源与延迟 |
| sidecar 资源 | 每 Pod 约 100m CPU / 128Mi | 大规模要调 |
| 控制面内存 | 数百 MiB | — |

> 注意：全 namespace 注入会带来**每 Pod 一个 sidecar 的资源开销**。当前 CPU 请求已 71%，不建议再扩大注入范围。

## 9. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 5 项 |
| 每周 | `istioctl analyze -A`；看 proxy 版本是否一致 |
| 每月 | 复核注入范围；复核 mTLS 策略 |
| 每季 | 升级（先 istiod 后数据面）；清理无用 VirtualService |

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 某 Pod 网络不通 | `kubectl logs <pod> -c istio-proxy` | sidecar 启动失败 / 证书问题 |
| 新 Pod 一直 `Init` | `describe pod \| grep istio-init` | 注入的 init 容器权限或镜像问题 |
| 证书告警一直响 | 看告警表达式是否用了天级阈值 | 应为秒级（`< 3600`） |
| `proxy-status` 有 STALE | `istioctl analyze` | 配置有误或 istiod 压力大 |
| 开了注入但没生效 | `kubectl get pod -o jsonpath='{.metadata.annotations}'` | 命名空间 label 有但 Pod 是旧的 |