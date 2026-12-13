---
title: istio 对接
service: istio
type: interop
env: [all]
version: 1.31.5
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/istio/
---

# istio 对接

## 1 我在链路里的位置

**L7 网格层，改的是「Pod 之间的流量」，不是「用户到 Pod」。**

```
用户 ──► gateway（nginx，不经网格）
业务 Pod A ──► sidecar A ──mTLS──► sidecar B ──► 业务 Pod B
                    │
                    ├── istiod（15012 下发配置 / 15014 指标）
                    └── 15020（merged metrics，Prometheus 抓）
```

**关键边界**：外部用户流量走 gateway，**不经 Istio ingressgateway**（两套入口并存，当前实际生效的是 gateway）。Istio 的 ingressgateway 装了但未承接生产域名。

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 上游 | kube-apiserver | 443 | 读 Service/Endpoint |
| 下游 | 注入的 Pod | 15001/15006（透明劫持） | 需 `istio-injection=enabled` |
| 下游 | prometheus | 15020（mesh）、15014（istiod） | 两个 job |
| 下游 | kiali | 20001（Basic） | 读 istio API |
| 下游 | jaeger | 通过 collector | trace 由 OTel 负责，**不是** envoy 直接发 |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 版本 | 1.31.5（`pilot`/`proxyv2`） | — |
| 命名空间 | `istio-system` | istiod + ingress + egress + kiali |
| 注入方式 | ns label `istio-injection=enabled` | 当前**全量注入**（问题根源） |
| mTLS | 默认 PERMISSIVE→STRICT 可调 | STRICT 时无 sidecar 的 Pod 直接不通 |
| Kiali | `https://kiali.corp.local`（Basic monitoring） | → 20001 |

## 4 全量注入带来的三个问题（本环境真实踩过）

| 问题 | 机制 | 现象 |
|---|---|---|
| `TargetDown xxx:15020` 反复触发 | Prometheus 按 istio-mesh 抓全 ns 的 15020，但基础设施 ns 的 Pod 没有 proxy | 告警每 4h 一次，删了又来 |
| 基础设施被劫持 | argocd/harbor/jenkins/monitoring 的出入流量都过 envoy | 排障时「多一跳」，延迟 +1~3ms，日志出现 `upstream connect error` |
| istiod 重启放大 | 所有 sidecar 同时重连 | 控制面抖一下，全网关短暂 503 |

**判定「这个 ns 该不该注入」**：

| ns | 要不要网格 | 理由 |
|---|---|---|
| `otel-demo`、`maven-gitops-*` | 要 | 需要灰度/镜像/故障注入演示 |
| `argocd`、`monitoring`、`harbor`、`jenkins`、`elk` | **不要** | 基础设施，不参与业务治理，注入只增加故障点 |
| `istio-system` | 不要 | 控制面自身 |

## 5 修法（收窄注入范围）

```bash
# ① 关掉不需要网格的 ns
for ns in argocd monitoring harbor jenkins elk sonar artifactory nexus keycloak openproject cattle-system; do
  kubectl label ns $ns istio-injection- --overwrite
done
# 看到什么算成功：namespace/xxx labeled

# ② 重启这些 ns 的 Pod 才会真正移除 sidecar（滚动，不会全断）
kubectl -n argocd rollout restart deploy
# ③ 收窄 Prometheus 的 istio-mesh 抓取，只保留注入的 ns
#    prometheus-config 里 istio-mesh 的 relabel 加 namespace 白名单
kubectl -n monitoring exec deploy/prometheus -- wget -qO- --post-data='' http://localhost:9090/-/reload
# 看到什么算成功：Targets 页 istio-mesh 只剩注入 ns 的实例，且全 UP
```

## 6 自检

```bash
# ① 控制面
kubectl -n istio-system get pod -l app=istiod
# 看到什么算成功：Running

# ② 版本一致
istioctl version 2>/dev/null || kubectl -n istio-system get pod -l app=istiod -o jsonpath='{.items[0].spec.containers[0].image}'
# 看到什么算成功：1.31.5，控制面与数据面一致

# ③ 某个 Pod 有没有 sidecar
kubectl -n otel-demo get pod -o jsonpath='{.items[0].spec.containers[*].name}'
# 看到什么算成功：含 istio-proxy

# ④ mTLS 状态
istioctl x describe pod -n otel-demo <pod> 2>/dev/null | head -20
# 看到什么算成功：mTLS 显示 STRICT/PERMISSIVE 与预期一致

# ⑤ Kiali 能看到拓扑
curl -sk -u monitoring:$GATEWAY_BASIC_PASS -o /dev/null -w '%{http_code}\n' https://kiali.corp.local/
# 看到什么算成功：200
```

## 7 相关

- [istio 说明](../01-guide/istio-说明.md)
- [Istio 服务网格](../02-install/Istio服务网格.md)
- [注入范围治理](../07-config/注入范围治理.md)
- [Kiali 服务网格 UI](../06-runbook/Kiali服务网格UI.md)
- [监控与告警对接](../../../70-关联与对接/interop/07-config/监控与告警对接.md)
