---
title: 网关运维手册
service: gateway
type: ops
env: [dev, test, prod]
version: nginx 1.27-alpine
status: active
owner: Morning
updated: 2026-12-14
paths: gateway/, manifests/gateway/
---

# 网关运维手册

> **19 个 `*.corp.local` 全部从这一个网关进**（VIP `192.168.200.210`）。它是全站唯一的南北向入口，改错一次等于全站 502。所以这篇的重点不是"怎么改"，而是**改之前怎么校验、改之后怎么确认、坏的时候怎么 30 秒回退**。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| `gateway/nginx.conf` 路由、TLS、Basic Auth、安全响应头 | 后端服务是否健康（下游各自手册） |
| ConfigMap 生成与发布、漂移检测 | DNS 解析（`10-平台基础/network/`） |
| 证书装载与到期提醒 | VIP 分配（MetalLB） |
| 19 个域名的状态码基线 | 业务逻辑 |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 副本数 | `kubectl -n gateway get deploy gateway` | `2/2` | 1/2 说明单副本在重启，先看事件 |
| 2 | 配置语法 | `kubectl -n gateway exec deploy/gateway -- nginx -t` | `syntax is ok` / `test is successful` | 语法错就是 CM 写坏了，立刻回滚 |
| 3 | 19 站回归 | `bash scripts/gateway/447-verify-no-nodeport.sh` | 与 `gateway/expected-status.tsv` 一致（19 行） | 单站失败看 §4 分流 |
| 4 | 配置漂移 | `bash scripts/gateway/drift-check.sh` | `exit 0`（无漂移） | 非 0 = 集群 CM 与仓库不一致，见 §3 |
| 5 | 后端 IP 漂移 | `bash scripts/gateway/432-check-backend-ips.sh` | 无差异 | Service 重建过，需重新生成 CM |
| 6 | 证书剩余 | `echo \| openssl s_client -connect 192.168.200.210:443 -servername gitlab.corp.local 2>/dev/null \| openssl x509 -noout -enddate` | `2029-03-01` 前后 | 见 §6 |

## 3. 改配置的标准动作（三步入库）

**唯一源是仓库里的 `gateway/nginx.conf`**，不要直接 `kubectl edit cm`。

```bash
# 1) 改源文件（本地）
vim gateway/nginx.conf

# 2) 生成 ConfigMap 段（脚本会做语法自检）
bash scripts/gateway/448-gen-configmap.sh

# 3) 发布：apply CM + 滚动重启两个副本
bash scripts/gateway/apply.sh
```

发布后立刻做两件事：

```bash
kubectl -n gateway rollout status deploy/gateway --timeout=90s
bash scripts/gateway/447-verify-no-nodeport.sh
```

**回退**（30 秒内完成）：

```bash
git checkout -- gateway/nginx.conf
bash scripts/gateway/448-gen-configmap.sh && bash scripts/gateway/apply.sh
```

## 4. 单站不通时的分流顺序

按这个顺序查，每一步都能排除一片范围：

| 步骤 | 命令 | 结论 |
| --- | --- | --- |
| 1 | `curl -sk -o /dev/null -w '%{http_code}' https://<域名>/` | 有响应 → 网关正常，问题在后端 |
| 2 | `curl -sk https://192.168.200.210/ -H 'Host: <域名>' -o /dev/null -w '%{http_code}'` | 直连 VIP 也失败 → 网关或 VIP 层 |
| 3 | `kubectl -n gateway logs deploy/gateway --tail=50 \| grep <域名>` | 有 `connect() failed` → 后端 IP 变了 |
| 4 | `bash scripts/gateway/432-check-backend-ips.sh` | 列出差异，重新生成 CM |
| 5 | `kubectl -n <ns> get svc <name>` | 确认后端 Service 存在且端口对 |

详细流量路径见 `06-排障/流量走向与故障排查.md`。

## 5. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 访问日志 | `kubectl -n gateway logs deploy/gateway --tail=100`（stdout，同时进 ES） |
| 错误日志 | 同上，grep `error` / `upstream` |
| 状态码分布 | Kibana 搜 `kubernetes.container.name:gateway`，按 `http.response.status_code` 聚合 |
| 探测 | blackbox-exporter 每 30s 探 19 个域名，指标 `probe_success`，告警 `EntryProbeFailed` |
| 指标 | `nginx_connections_active` / `nginx_http_requests_total`（如已开 stub_status） |

## 6. 证书

- 当前：内部 CA 签发通配符 `*.corp.local`，SAN 含 `*.corp.local` 与 10 个显式域名，**2029-03-01 到期**
- 装载方式：Secret `gateway-tls` 挂到 `/etc/nginx/certs`，改证书要 `rollout restart`
- 到期前 60 天更换；换完用 §2 第 6 条验证，再跑一次 19 站回归

## 7. 安全基线（别随手改掉）

| 项 | 现状 | 为什么不能动 |
| --- | --- | --- |
| 后端用 ClusterIP 写死 | 全部 `set $backend <ip>` | 宿主代理解析污染，用域名必 502 |
| 监控类站点 Basic Auth | prometheus / alertmanager / thanos / longhorn / kiali / kibana | 这些系统自身无认证或弱认证 |
| 安全响应头 | `X-Frame-Options`、`X-Content-Type-Options` 等 | 防点击劫持与 MIME 嗅探 |
| NodePort | 0 个 | 绕过网关等于绕过 TLS 与认证 |

## 8. 容量水位

| 项 | 当前 | 说明 |
| --- | --- | --- |
| 副本 | 2 | 单节点下两个副本可能在同一节点，**不具备真正高可用** |
| 连接数 | 看 `nginx_connections_active` | 正常 < 200 |
| 单请求体上限 | `client_max_body_size` | 影响 GitLab/Harbor 大包上传 |

## 9. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 3 项 |
| 每周 | 跑 `drift-check.sh`；看 19 站状态码有没有变化 |
| 每月 | 核对证书剩余天数；清理日志（网关日志也会进 ES，注意索引增长） |
| 每季 | 复核 Basic Auth 账号；复核安全头与限流配置 |

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 全站 502 | `kubectl -n gateway get pod` | 网关 Pod 挂了或 CM 写坏 |
| 全站 404（但有响应） | `curl -sk https://192.168.200.210/ -H 'Host: xxx' -o /dev/null -w '%{http_code}'` | `server_name` 不匹配，落到 `server_name _` 兜底 |
| 单站 401 | 看该 server 段的 `auth_basic` | 监控类站点开了 Basic Auth，属正常 |
| 上传大文件失败 | `grep client_max_body_size gateway/nginx.conf` | 上限太小，返回 413 |
| 证书告警 | `openssl s_client` | 证书过期或 SAN 不含该域名 |