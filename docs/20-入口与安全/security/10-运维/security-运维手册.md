---
title: 安全运维手册
service: security
type: ops
env: [dev, test, prod]
version: v1
status: active
owner: Morning
updated: 2026-12-14
paths: scripts/secrets/, docs/20-入口与安全/security/
---

# 安全运维手册

> 这是一个**域级虚拟服务**，没有独立进程。它管的是"全站的安全基线有没有退化"——暴露面、凭据、TLS、镜像漏洞、日志留痕。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| 暴露面基线（NodePort 是否归零、哪些端口对外） | 各组件自身的认证实现 |
| 凭据治理（明文扫描、轮换策略、`.env` 管理） | 业务代码的漏洞 |
| TLS 覆盖与证书到期 | 网络策略的具体实现（`network/`） |
| 镜像漏洞扫描结果跟踪（Trivy） | 主机加固（系统层） |
| 审计留痕（谁改了网关、谁迁了数据） | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | NodePort 仍为 0 | `kubectl get svc -A --field-selector spec.type=NodePort` | 无输出 | 有输出立刻查是谁建的 |
| 2 | 暴露的 LB | `kubectl get svc -A --field-selector spec.type=LoadBalancer` | 只有 2 个（`corp-istio` = 210 在役 / 旧 `gateway` = 213 回滚态），且 `kubectl get ingress -A` 为 0 | 多出来的要确认来源 |
| 3 | 明文凭据 | `python scripts/secrets/scan.py` | 0 命中 | 有命中先撤掉再处理 |
| 4 | `.env` 没进库 | `git ls-files \| grep -x '.env'` | 无输出 | 立刻 `git rm --cached .env` |
| 5 | 证书剩余 | `openssl s_client -connect 192.168.200.210:443 -servername gitlab.corp.local </dev/null 2>/dev/null \| openssl x509 -noout -dates` | 2029-03 前 | < 60 天就要换 |
| 6 | 高危镜像漏洞 | Harbor → 项目 → 镜像 → Trivy 结果 | 无 Critical 未处理 | 见 §5 |

## 3. 当前安全基线（这就是"现状"，别以为比这更好）

| 层 | 现状 | 风险等级 |
| --- | --- | --- |
| 南北向入口 | 19 域名全部走网关，**0 个 NodePort** | 已收敛，低 |
| 但 | 3 个 LoadBalancer 仍带**隐式 nodePort**，`IP:3xxxx` 可绕 | 中（见根 README §4.2） |
| 监控类系统 | 网关 Basic Auth（prometheus/alertmanager/thanos/longhorn/kiali/kibana） | 中，弱认证 |
| Elasticsearch | `xpack.security.enabled=false`，**匿名可读写删索引** | 中，仅靠 ClusterIP 收敛 |
| 集群内流量 | 明文 HTTP、LDAP 389，无 mTLS（除 Istio 命名空间） | 中 |
| Grafana | 本地 admin 登录，没接 Keycloak | 低 |
| 日志与审计 | 全量进 ES，可查 | 好 |
| 备份 | 有目录无调度 | 高（数据丢失风险） |

## 4. 凭据治理

```bash
# 全仓扫描（pre-commit/pre-push 钩子也会跑）
python scripts/secrets/scan.py

# 只有 .env 是允许放真实口令的地方（未跟踪）
cat .env.example        # 看有哪些键
```

规则：

1. 明文口令只允许出现在 `.env`（未跟踪）和 K8s Secret
2. 文档、脚本、YAML 里一律写 `__PLACEHOLDER__` 或 `$变量`
3. 轮换顺序：先改系统 → 再改 `.env`/Secret → 最后重启依赖它的组件
4. 测试环境**已明确放弃例行口令轮换**，但新增组件仍必须走占位符

## 5. 镜像漏洞（Trivy）

```bash
# 命令行扫（需 Harbor 凭据）
trivy image --severity HIGH,CRITICAL harbor.corp.local/library/nginx:1.27-alpine

# 看 Harbor 里的扫描结果
# 浏览器 → harbor.corp.local → 项目 → 仓库 → 某个 tag → 漏洞页
```

处理原则：

| 级别 | 动作 |
| --- | --- |
| Critical（有修复版本） | 本周内升级基础镜像 |
| High（有修复版本） | 下个发版周期处理 |
| 无修复版本 | 记录到本文档，接受风险并写明原因 |
| 系统包类（glibc/openssl） | 优先换更小的基础镜像（distroless/alpine） |

## 6. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 3 项 |
| 每周 | 扫一次全仓凭据；看 Trivy 新增 Critical |
| 每月 | 复核 3 个 LB 的隐式 nodePort；复核 Basic Auth 账号清单 |
| 每季 | 复核本文档 §3 基线是否退化；更新 `.env.example` |

## 7. 变更与回退

- 收紧策略（比如给 ES 开认证）属于**多组件联动变更**：ES → Logstash → Filebeat → Kibana → Grafana 数据源，五处要一起改，改前先在临时命名空间验证
- 回退：安全策略回退一律走 git revert + 重新 apply，不要手改线上

## 8. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 突然多出 NodePort | `kubectl get svc -A --field-selector spec.type=NodePort` | 有人用 `kubectl expose` 或 Helm chart 默认 NodePort |
| 提交被 pre-commit 拦 | 看钩子输出 | 暂存区有 `.env` 或明文口令 |
| 扫描器大量报错 | `python scripts/secrets/scan.py` | 规则误报，需要加白名单 |
| 证书告警 | `openssl s_client` | 到期或 SAN 不含域名 |