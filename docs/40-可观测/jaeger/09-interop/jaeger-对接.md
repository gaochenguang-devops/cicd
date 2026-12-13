---
title: jaeger 对接
service: jaeger
type: interop
env: [all]
version: 2.23.0
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/tracing/
---

# jaeger 对接

## 1 我在链路里的位置

**L5 的链路终点，只存不采。** 采集在 otel-collector，我负责存与查。

```
otel-collector ──OTLP 4317──► jaeger
                                ├── badger（5Gi longhorn）落盘
                                ├── UI 16686 ← gateway ← 用户
                                ├── metrics 8888 ← prometheus（job jaeger）
                                └── Kiali 读我（网格拓扑里的 trace 跳转）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 上游 | otel-collector | OTLP gRPC 4317 / HTTP 4318 | 唯一数据源 |
| 下游 | 用户 | HTTP 16686（经 gateway `https://jaeger.corp.local`） | 无认证 |
| 下游 | Kiali | HTTP API | trace 跳转 |
| 被监控 | Prometheus | 8888 `/metrics` | job `jaeger` |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| UI 端口 | 16686 | gateway 的 `proxy_pass` 必须是 **http**（jaeger-query 不监听 443） |
| OTLP 端口 | 4317 / 4318 | collector 直连 Service，不经 gateway |
| 存储 | badger 5Gi（Longhorn） | 单机模式，无副本 |
| 保留期 | 默认按容量滚动 | 5Gi 大约存几天，取决于流量 |

**曾经报 `ERR_INVALID_RESPONSE` 的根因**：gateway 里写成了 `proxy_pass https://$backend`，而 jaeger-query 是 http/16686，TLS 握手失败直接返回非法响应。修法：改成 `http://`。

## 4 关键配置

```nginx
server {
    listen 443 ssl;
    server_name jaeger.corp.local;
    set $backend 10.97.226.212:16686;   # http，不是 https
    location / {
        proxy_pass http://$backend;
        proxy_set_header Host $host;
    }
}
```

## 5 自检

```bash
# ① 服务活着
curl -s -o /dev/null -w '%{http_code}\n' http://jaeger.tracing:16686/
# 看到什么算成功：200

# ② 有哪些服务（最直接的可用性判据）
curl -s http://jaeger.tracing:16686/api/services
# 看到什么算成功：{"data":[...]} 非空

# ③ 某服务最近有没有 trace
curl -s 'http://jaeger.tracing:16686/api/traces?service=order-service&limit=1' | head -c 200
# 看到什么算成功：返回 traceID 与 spans

# ④ 经 gateway 也能通（验证入口这一跳）
curl -sk -o /dev/null -w '%{http_code}\n' https://jaeger.corp.local/
# 看到什么算成功：200；ERR_INVALID_RESPONSE = 上游协议写成 https 了

# ⑤ 存储卷状态
kubectl -n tracing get pvc
# 看到什么算成功：Bound
```

## 6 相关

- [jaeger 说明](../01-guide/jaeger-说明.md)
- [Jaeger 分布式追踪](../02-install/Jaeger分布式追踪.md)
- [日志与链路对接](../../../70-关联与对接/interop/07-config/日志与链路对接.md)
- [otel 对接](../../otel/09-interop/otel-对接.md)
- [入口与域名对接](../../../70-关联与对接/interop/07-config/入口与域名对接.md)
