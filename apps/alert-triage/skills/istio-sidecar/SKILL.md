---
name: istio-sidecar
description: Istio sidecar 与网格采集告警处置，覆盖 15020/15021 抓取失败、istio-mesh TargetDown、注入后启动异常
version: 1.0.0
tags: [istio, istio-mesh, 15020, sidecar, envoy, proxy]
tools: [prometheus_query_range, k8s_describe_object, k8s_list_events, k8s_list_pods]
references:
  - references/sidecar-cheatsheet.md
---

# Istio sidecar 告警处置规范

## 关键认知
`job="istio-mesh"` 抓的是每个 Pod 的 **15020（merge metrics）**，不是业务端口。
它掉线 **不代表业务不可用**，绝大多数是 Pod 生命周期事件导致的采集空窗。

## 分流判断（30 秒内可判）
1. Pod 年龄 < 5 分钟 且 容器 2/2 ready → **重建抖动**，等 60s 自愈，不做任何操作。
2. Pod 1/2 ready，istio-proxy 在 waiting/starting → sidecar 未起来，看 istio-proxy 日志。
3. Pod 处于 Terminating → Endpoints 尚未摘除，属必然空窗。
4. 多个命名空间同时出现 → 上游问题（istiod / CA / xDS），不是单个 Pod。

## 证据
- `prometheus_query_range('up{job="istio-mesh",namespace="<ns>"}')` 看是全体掉还是单点掉。
- `k8s_describe_object("pod", ns, pod)` 看容器 ready 与 restarts。
- `k8s_list_events(namespace, involve=pod)` 看 `Unhealthy: connection refused` 的时间点。
- istio-proxy 日志关键字：`xDS`、`SDS`、`certificate`、`failed to start`。

## 处置
- 抖动：不动，必要时对该 Pod 加 5 分钟 silence。
- sidecar 反复重启：检查 istiod 是否可用、CA 是否过期、是否被 NetworkPolicy 挡住 15012。
- 全命名空间掉线：先修 istiod，再回看 target。

## 不要做
- 不要因为 15020 掉线就重启业务 Pod。
- 不要关闭 15020 抓取来「消除告警」，那会让服务网格可视性彻底失效。
