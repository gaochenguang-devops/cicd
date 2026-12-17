## argocd-outofsync-自动漂移

现象：ArgoCD Application 状态 OutOfSync，同步后立刻又 OutOfSync。常见原因：1) HPA 修改了 /scale 子资源，Git 里写死 replicas，ArgoCD 一直想改回去；2) 有 MutatingWebhook 注入 sidecar 或默认字段（Istio、Kyverno），Git 清单没有这些字段；3) 控制器写入了 status 以外的默认值。处置：在 Application 的 spec.ignoreDifferences 里按 Group/Kind/jsonPointers 忽略 replicas 与注解等字段，并对 /scale 子资源单独配置；进阶用 ServerSideApply 减少三方合并冲突。验证：kubectl -n argocd get app 名称 -o jsonpath 查看 status.resources，定位 diff 的具体字段，再决定忽略还是改清单。

<!-- source: 手工录入 | imported: 2026-12-17 10:34 -->
