# apps/ —— 示例应用源码

目前只有一套：`otel-demo/`（三语言微服务，用来验证指标/日志/链路三条链）。

| 子目录 | 语言 | 作用 |
|---|---|---|
| `otel-demo/api-gateway/` | Go | 入口，`otelhttp` 中间件 + 手工 span |
| `otel-demo/order-service/` | Java | `-javaagent` 零代码埋点，Redis 幂等 |
| `otel-demo/payment-service/` | Python | 自动 instrumentation + 手工 span，模拟银行网关（含 10% 拒付） |
| `otel-demo/loadgen/` | Go | 压测器，随机 user_id 才压得出完整链路 |
| `otel-demo/k8s/` | — | 三服务的 Deployment/Service 清单 |

构建与部署步骤见 `docs/40-可观测/otel/02-安装/`，镜像已推到 Harbor 的 `apps` 项目。

> 业务主链路示例工程在 `pipeline/jenkins/demo-maven/`（Maven + Helm + 12 阶段流水线），不在本目录——两者的区别：本目录是**可观测性验证用**，那个是**交付流水线用**。
