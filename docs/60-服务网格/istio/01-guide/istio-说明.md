---
title: Istio 是什么
service: istio
type: guide
env: [dev, test, prod]
version: 1.31.5
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/istio/
---

# Istio 是什么

## 1. 一句话

**服务网格**：给每个 Pod 塞一个代理（sidecar），所有进出流量都过它。于是「限流、灰度、熔断、mTLS 加密、链路 span」都不用改代码，配置一下就有。

代价是**复杂度**：多了一个容器、多了一层网络、多了一堆要理解的 CRD。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 流量治理（灰度/分流/故障注入） | 不做入口负载均衡（那是 MetalLB + gateway） |
| 服务间 mTLS（自动证书轮换） | 不做 API 网关的认证鉴权（那是 gateway + Keycloak） |
| 统一的 L7 指标（`istio_requests_total`） | 不做应用层重试语义（要配才有效） |
| 自动生成链路 span（不用改代码） | 不做日志收集 |

**和 gateway 的分工**：`gateway`（nginx）管**南北向**（用户 → 集群），Istio 管**东西向**（服务 ↔ 服务）。两者不冲突。

## 3. 在你这套环境里长什么样

```
用户 → gateway.corp.local（nginx，192.168.200.210:443）
         │
         ▼
   istio-ingressgateway（ns istio-system）
         │
         ├── virtualservice 分流
         ▼
   业务 Pod（含 istio-proxy sidecar，15001/15006 拦截）
         │  mTLS（自动证书）
         ▼
   另一个业务 Pod
         
   控制面：istiod 1.31.5（下发配置、签发证书）
   观测：kiali 2.36.0（拓扑图）
```

| 项 | 值 |
|---|---|
| 版本 | `pilot/proxyv2:1.31.5` |
| 命名空间 | `istio-system`（控制面）、业务命名空间（数据面） |
| 组件 | `istiod`、`istio-ingressgateway`、`istio-egressgateway`、`kiali` |
| Kiali 入口 | `https://kiali.corp.local` |
| sidecar 端口 | 15001（出）、15006（入）、15020（合并指标）、15090（envoy 指标） |
| mTLS | 默认 `PERMISSIVE`（同时接受明文和加密） |
| 注入方式 | namespace label `istio-injection=enabled` |

**当前状态（重要）**：**所有 namespace 都开了注入**。这带来一个问题——`argocd`、`monitoring` 这类**不使用网格**的组件也被注入了 sidecar，它们的 `15020` 端口被 Prometheus 抓，但 sidecar 重启时端口短暂不可用 → **`TargetDown` 告警反复触发**。治理方案见 [`07-config/注入范围治理.md`](../07-config/注入范围治理.md)。

## 4. 必须知道的 5 个概念

**Sidecar（`istio-proxy`）**：Envoy 代理，注入到每个 Pod。**它挂了整个 Pod 就不 Ready**，这是网格最常见故障源。

**VirtualService**：路由规则。「把 `/v2` 的 20% 流量给 v2 版本」就写在这里。

**DestinationRule**：目标策略。`subset`（版本分组）、`connectionPool`、`outlierDetection`（熔断）在这里。

**mTLS**：网格内自动加密。`PERMISSIVE` = 明文+加密都收（迁移期用），`STRICT` = 只收加密。

**`15020` 端口**：sidecar 的「合并指标端口」，把 Envoy 指标和应用指标合成一个 `/stats/prometheus`。**这是 `TargetDown` 里最常见的目标**。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| K8s | 通过 CRD 和 admission webhook 介入 |
| business Pod | 注入 sidecar |
| gateway（nginx） | 南北向入口，与网格串联 |
| Prometheus | 抓 `15020`/`15090` 指标 |
| OTel Collector | 收 sidecar 产生的 span |
| Grafana | 业务 RED 看板的数据来源 |
| Kiali | 网格拓扑可视化 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| Kiali（拓扑/配置校验） | `https://kiali.corp.local` |
| istiod 调试接口 | `istiod.istio-system:15014/debug/...` |
| Envoy admin | Pod 内 `localhost:15000` |
| 命令行 | `istioctl`（在 `manifests/istio/bin` 或节点上） |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| Pod 一直是 `1/2 Running` | sidecar 没起（镜像拉不到 / 资源不足） |
| 服务间调用 503 | VirtualService 路由到了不存在的 subset |
| 调用超时但服务本身正常 | sidecar 的 `outlierDetection` 摘了节点 |
| `TargetDown` 报 `xxx:15020` | 见 [`../istio/06-runbook/`](../06-runbook/Istio服务网格手册.md) |
| mTLS 报 `upstream connect error` | 一边 STRICT 一边 PERMISSIVE |
| Kiali 打不开 | 见 [`06-runbook/Kiali服务网格UI.md`](../06-runbook/Kiali服务网格UI.md) |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么看拓扑、配灰度、排 503 | [`03-usage/istio-使用手册.md`](../03-usage/istio-使用手册.md) |
| 部署过程 | [`02-install/Istio服务网格.md`](../02-install/Istio服务网格.md) |
| 全量操作手册 | [`06-runbook/Istio服务网格手册.md`](../06-runbook/Istio服务网格手册.md) |
| Kiali 怎么用 | [`06-runbook/Kiali服务网格UI.md`](../06-runbook/Kiali服务网格UI.md) |
| **注入范围怎么收敛**（解决 TargetDown） | [`07-config/注入范围治理.md`](../07-config/注入范围治理.md) |
| 回退 | [`05-rollback/Istio-回退.md`](../05-rollback/Istio-回退.md) |
