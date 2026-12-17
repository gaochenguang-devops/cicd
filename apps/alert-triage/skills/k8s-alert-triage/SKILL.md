---
name: k8s-alert-triage
description: Kubernetes 工作负载类告警的分流与定责流程，覆盖 Pod 异常、Deployment 副本不一致、重启风暴、Pending、镜像拉取失败
version: 1.0.0
tags: [pod, kube, deployment, statefulset, replicas, workload, container]
tools: [k8s_list_pods, k8s_describe_object, k8s_list_events, elk_search_logs, prometheus_query_range]
references:
  - references/decision-tree.md
---

# K8s 工作负载告警处置规范

## 第一步：先定「影响面」
1. `k8s_list_pods(namespace, label)` 看同 label 的 Pod：只有 1 个异常 → 单实例问题；全部异常 → 配置/镜像/依赖问题。
2. 再看 Pod 分布：异常 Pod 集中在同一节点 → 查节点；分散 → 查应用本身。

## 第二步：按现象分组
| 现象 | 首要怀疑 | 证据来源 |
|---|---|---|
| CrashLoopBackOff | 启动即退出（配置/依赖/权限） | 上次日志 `--previous`、exit code |
| ImagePullBackOff | 镜像地址/tag/凭据/Harbor 可达性 | events 里 Failed to pull |
| Pending | 资源不足 / PVC 未绑定 / 污点 | events 里 Insufficient、FailedScheduling |
| Running 但 0/1 Ready | 探针配置过严 或 应用未就绪 | probe failed 事件 |
| OOMKilled | limit 过小 或 内存泄漏 | lastState.terminated.reason |

## 第三步：证据优先级（必须按顺序）
1. `k8s_list_events(namespace, involve=<pod>)` —— 直接原因几乎总在事件里。
2. `k8s_describe_object("pod", ns, pod)` —— 容器 ready/restarts/last_reason。
3. `elk_search_logs(pod + error)` —— 报错原文，判断是应用 bug 还是依赖不可达。
4. `prometheus_query_range` restarts 曲线 —— 判断是「一次崩」还是「反复崩」。

## 第四步：处置
- 配置/镜像类：改 Git 清单 → 走流水线，**禁止**直接 kubectl edit（会被 ArgoCD 回滚）。
- 单 Pod 卡死且业务已降级：可删 Pod 让它重建（高危动作，需审批）。
- 资源类：先 `kubectl top` 拿真实用量再调 request/limit，不要凭感觉翻倍。

## 禁止事项
- 不要在未看事件前就重启，会丢证据。
- 不要为了消除告警把探针阈值改宽，那是掩盖问题。
- ReplicasMismatch 且是 HPA 引起的，不要手工 scale，去改 ArgoCD ignoreDifferences。
