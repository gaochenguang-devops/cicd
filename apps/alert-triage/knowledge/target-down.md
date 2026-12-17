# 指标采集类故障知识库

## TargetDown：抓取目标掉线
判据：Prometheus 连续两个抓取周期拿不到该 target，`up == 0`，告警 for 2m。
影响面判断先看「同 job 存活数」：`count(up{job="<job>"} == 1)`。若与期望实例数一致，说明只是单点空窗；若整体下降，是采集面问题。

常见原因与验证：
1. Pod 重建（Endpoints 已更新，新 Pod 尚未监听）→ `kubectl get pod -w` 观察 ready 从 1/2 到 2/2，通常 60 秒内自愈。
2. exporter 容器 CrashLoop 但 Pod 仍 Running（restartPolicy 让 Pod 不退出）→ 看 `containerStatuses[].state.waiting.reason`。
3. ServiceMonitor/PodMonitor 的 port 名与容器 port 名不一致 → 看 `kubectl get servicemonitor -o yaml` 的 endpoints.port。
4. NetworkPolicy 阻断 → 从 Prometheus Pod 里 `curl -sv <target>:<port>/metrics`。
5. mTLS/证书 → 目标要求 https 而采集配置是 http。

处置原则：
- 同命名空间多个 target 一起掉，先修采集器或网络，不要逐个重启业务。
- 单 target 掉：修 ServiceMonitor 或滚动重启目标工作负载。
- 严禁通过删除抓取配置来「消除告警」，那等于放弃可观测性。

## 抓取抖动与 Scrape Timeout
`scrape_duration_seconds` 接近 `scrape_timeout` 时，抓取会随机失败，表现为 up 在 1/0 之间跳。
排查：`histogram_quantile(0.99, rate(scrape_duration_seconds_bucket[5m]))`。超过 timeout 的 50% 就要查目标端 metrics 端点耗时（大 cardinality、慢查询、同步 IO）。

## Prometheus 自身过载
症状：抓取普遍超时、规则评估延迟、内存持续上涨。
`prometheus_tsdb_head_series` 是核心指标，单实例超过 200 万就要考虑分片或做指标裁剪。
`prometheus_rule_evaluation_duration_seconds` 超过评估间隔说明规则算不动，需要降聚合复杂度或改用 recording rule 预计算。
