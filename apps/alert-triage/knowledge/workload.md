# 工作负载与交付故障知识库

## CrashLoopBackOff 定位
退出码是第一线索：
- 1：应用自身报错（配置错、依赖不可达、权限）。看日志最后 50 行。
- 137：被 SIGKILL，通常是 OOMKilled（看 lastState.terminated.reason）或 liveness 探针超时被杀。
- 126/127：命令或解释器不存在（镜像 ENTRYPOINT 被覆盖）。
- 143：SIGTERM，通常是被正常终止（滚动更新期间正常）。

探针误杀识别：日志里应用明明启动成功，但容器周期性重启，且 `kubectl describe` 有 `Liveness probe failed`。此时调 `initialDelaySeconds`/`failureThreshold`，不要一味加 timeout。

## ImagePullBackOff
按概率：tag 不存在 > 凭据缺失/过期 > Harbor 不可达 > 节点磁盘满导致拉取失败。
验证：节点上 `crictl pull <image>` 直接复现；`kubectl get secret <regcred> -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d` 确认凭据归属正确的 registry host。

## Pending
`FailedScheduling` 事件的 message 直接给出原因：
- `Insufficient cpu/memory`：requests 过大或节点被占满。
- `node(s) had untolerated taint`：需要加 toleration。
- `persistentvolumeclaim not found/bound`：PVC 未绑定（Longhorn 无可用节点或 SC 不存在）。
- `node(s) didn't match Pod's node affinity`：亲和性写死节点名，节点重建后失效。

## KubeHpaMaxedOut / 副本数冲突
HPA 与 GitOps 冲突的本质：HPA 写 `spec.replicas`，ArgoCD 认为集群状态偏离 Git。
正确解法是 ArgoCD 侧 `ignoreDifferences` 忽略 `/spec/replicas`，**不是**关掉 HPA，也不是关掉自动同步。
HPA 已到 max 说明容量真的不够：先看单副本是否成为瓶颈（CPU 不高但延迟涨），再决定提 maxReplicas 还是优化应用。
`TARGETS unknown` 说明 metrics 取不到：检查 metrics-server 与容器的 requests 是否设置（HPA 按 requests 百分比计算，没 requests 就没有百分比）。

## ArgoCD OutOfSync / SyncFailed
先看是谁改的：`argocd app diff` 显示差异字段。
- 只有 replicas 差异 → HPA，用 ignoreDifferences。
- 镜像或 ConfigMap 差异 → 有人手工改或流水线写回分支，改 Git 为准。
- 大量资源 NotFound → CRD 未安装或 namespace 缺失，看 sync 操作的 message。
- 凭据问题：repo-server 日志里 `authentication required`。
