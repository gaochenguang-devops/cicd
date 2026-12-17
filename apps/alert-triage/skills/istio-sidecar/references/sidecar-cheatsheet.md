## sidecar 速查

端口分工：
- 15000 istiod（控制面）
- 15001 envoy 出站
- 15006 envoy 入站
- 15020 merge prometheus metrics（istio-mesh 抓的就是它）
- 15021 健康检查
- 15090 envoy 自身指标（envoy-stats）

判断单点还是全局：
- 同命名空间其它 Pod 的 15020 是否也 down
- istiod Pod 是否 ready，xDS 推送是否正常
- 是否有 Namespace 级别的 NetworkPolicy 变更

常见日志关键字：
- failed to start → 引导失败，多为 iptables 权限或 UID 冲突
- xDS proxy error → 连不上 istiod 15012
- certificate expired → CA 或工作负载证书过期
