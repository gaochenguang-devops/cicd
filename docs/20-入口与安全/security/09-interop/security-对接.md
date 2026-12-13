---
title: security 对接
service: security
type: interop
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/
  - .githooks/
---

# security 对接

## 1 我在链路里的位置

**横切层，不在数据路径上。** 我不接收请求，只对「所有产品的配置与凭据」做只读审计。

```
security（审计规则 + 脚本）
 ├── 读 git 历史 → 凭据扫描（.githooks pre-commit / pre-push）
 ├── 读 K8s Secret / ConfigMap → 明文与弱口令检查
 ├── 读 gateway 配置 → 暴露面（哪些域名无认证）
 ├── 读 RBAC → 过宽权限
 └── 输出：问题清单（不自动改）
```

## 2 上下游

| 方向 | 对象 | 读取什么 | 频率 |
|---|---|---|---|
| 上游 | git 仓库 | 全历史提交内容 | 每次 commit/push |
| 上游 | K8s API | Secret、ConfigMap、RBAC | 月度 |
| 上游 | gateway | server 块、auth_basic | 月度 / 每次改域名 |
| 上游 | 各产品 | 对外暴露端口、匿名入口 | 月度 |
| 下游 | 无 | — | — |

## 3 审计范围（覆盖 26 个产品）

| 检查项 | 覆盖产品 | 判定 |
|---|---|---|
| 明文凭据入 git | 全部 | 命中即阻断 |
| Secret 内容是否 base64 当加密用 | 全部 | 提示（base64 ≠ 加密） |
| 域名无认证暴露 | prometheus/alertmanager/thanos/kibana/kiali/longhorn | 当前靠 Basic，可接受但需登记 |
| NodePort 暴露 | 全部 | 应全改 ClusterIP（已改） |
| RBAC 过宽（cluster-admin 给 SA） | jenkins/argocd/prometheus | 白名单登记 |
| 镜像扫描门禁 | harbor | Trivy 是否开启 + 是否阻断 HIGH/CRITICAL |
| 自签证书 | gateway/longhorn/rancher | 登记为已知风险 |

## 4 关键配置

```bash
# 凭据扫描（git hooks 已挂 .githooks）
git config core.hooksPath
# 看到什么算成功：.githooks

# 手动跑全历史扫描
git log -p --all | grep -nE '(PASSWORD|SECRET|TOKEN)\s*[=:]\s*[A-Za-z0-9+/]{12,}' | head
# 看到什么算成功：无输出（当前全历史 0 明文）
```

## 5 自检

```bash
# ① 当前树有没有明文口令
git grep -nE 'password\s*[:=]\s*["'"'"'][^"'"'"']{6,}' -- ':!*.example' | head
# 看到什么算成功：无输出

# ② 有多少 Secret 是「手写 YAML」而不是 sealed/external
kubectl get secret -A --no-headers | wc -l
# 仅作基线记录；新增 Secret 应走统一注入

# ③ 暴露面清单（无 Basic 且对外的）
kubectl -n gateway get cm gateway-nginx-conf -o jsonpath='{.data.nginx\.conf}' \
  | awk '/server_name/{d=$2} /auth_basic_user_file/{a=1} /^    }/{if(d&&!a)print d; d="";a=0}'
# 看到什么算成功：输出的域名与「访问层与证书」文档里登记的一致
```

## 6 相关

- [security 说明](../01-guide/security-说明.md)
- [全域安全防护方案](../08-design/全域安全防护方案.md)
- [凭据与泄露审计](../08-design/凭据与泄露审计.md)
- [gateway 对接](../../gateway/09-interop/gateway-对接.md)
- [分层依赖与故障域](../../../70-关联与对接/interop/08-design/分层依赖与故障域.md)
