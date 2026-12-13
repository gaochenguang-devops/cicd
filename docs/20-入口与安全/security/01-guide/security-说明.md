---
title: security 是什么
service: security
type: guide
env: [dev, test, prod]
version: n/a
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/gateway/
---

# security 是什么

## 1. 一句话

**一套「这套环境哪些地方有风险、各自用什么手段兜住」的成文方案**，不是一个软件。它把 20+ 个组件的安全配置收拢成五层模型，每层都有具体的落地组件和检查命令。

之所以单独建一个「虚拟产品」，是因为安全横跨所有组件——写在 Jenkins 文档里会漏掉 Harbor，写在 Harbor 里会漏掉网关。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 说清每层用什么东西防（可核查） | 不提供 WAF、IDS、态势感知（没有这些组件） |
| 凭据不入库（占位符 + 提交前扫描） | 不防内部人作恶（root 权限无法约束） |
| 镜像漏洞门禁（Trivy） | 不做运行时行为检测（无 Falco） |
| 统一的入口 Basic Auth 兜底 | 不做 MFA / 零信任 |
| 定期审计（凭据扫描、死链、过期文档） | 不合规认证（等保之类） |

**要清楚它的定位**：这是一套「实验环境的合理防护」，不是生产级安全体系。缺的东西在 §7 列清了。

## 3. 在你这套环境里长什么样

五层模型，从外到内：

| 层 | 威胁 | 落地手段 | 在哪配 |
|---|---|---|---|
| ① 入口 | 未授权访问、明文传输 | gateway TLS 终止 + Basic Auth + IP 白名单 | `20-入口与安全/gateway/` |
| ② 身份 | 弱口令、账号扩散 | Keycloak SSO + LDAP 统一目录 | `20-入口与安全/keycloak/`、`openldap/` |
| ③ 镜像 | 带漏洞的镜像上线 | Harbor + Trivy 扫描 + 流水线 Critical=0 门禁 | `30-交付流水线/harbor/`、`jenkins/` |
| ④ 运行时 | 容器逃逸、权限过大 | 非 root 运行、resources limits、RBAC 最小化 | 各产品 manifests |
| ⑤ 数据/凭据 | 口令进 Git、备份泄露 | `.env` + 占位符渲染 + pre-commit/pre-push 全历史扫描 | `scripts/secrets/` |

配套的三道自动化闸门：

| 闸门 | 时机 | 内容 |
|---|---|---|
| pre-commit | `git commit` | 暂存区无明文凭据 |
| pre-push | `git push` | **全部提交历史**无明文凭据 |
| 流水线 | 每次 tag | Sonar 质量门禁 + Trivy `Critical=0` |

## 4. 必须知道的 4 个概念

**占位符**：文档/脚本里不写真实口令，写 `${VAR}`（yaml/md）或 `__VAR__`（shell）。真实值只在本地 `.env` 里，`.env` 不进 Git。

**全历史扫描**：不只是看当前文件，而是 `git rev-list --all` 扫每一个提交。因为「删掉了但历史里还在」等于没删。

**Trivy 门禁**：镜像推到 Harbor 后自动扫描，流水线轮询 `scan_overview`，`Critical > 0` 直接失败。这是唯一能拦住「带洞镜像上线」的自动闸门。

**最小权限**：每个组件只给它必须的权限。例如 Jenkins 的 `ci-deployer` ServiceAccount 只能操作 3 个业务命名空间，不能读别人的 Secret。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| 所有组件 | 每层都对应到具体产品，方案是索引不是实现 |
| gateway | 第①层的实现者 |
| Keycloak + LDAP | 第②层 |
| Harbor + Trivy + Jenkins | 第③层 |
| `scripts/secrets/scan.py` + `.githooks/` | 第⑤层 |
| backup | 备份文件里含数据库 dump，`/backup` 权限必须 700 |

## 6. 从哪进去

没有 UI。检查靠命令：

```bash
python scripts/secrets/scan.py --only secret        # 全库明文扫描，0 为通过
pwsh -NoProfile -File scripts/docs/71-docs-audit.ps1 -Brief
curl -sk -o /dev/null -w '%{http_code}\n' https://jenkins.corp.local   # 401 = 网关 auth 生效
```

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 不确定某组件有没有做防护 | 查本文 §3 的表，再到对应产品文档确认 |
| 怀疑口令进了 Git | `python scripts/secrets/scan.py --only secret`，非 0 立即处置 |
| 发现一个高危漏洞镜像 | Harbor → 项目 → 镜像 → 看 Trivy 报告，决定升版或下线 |
| 有人能随便访问管理台 | 检查 gateway 该站点是否漏配 Basic Auth / 白名单 |
| 要加新组件 | 按 [`03-usage/security-使用手册.md`](../03-usage/security-使用手册.md) §3 的清单逐项过 |

**已知缺口**（方案里明确未覆盖）：

- 无 WAF / 限流只有 nginx 基础配置
- 无 MFA
- 无运行时检测（Falco）
- 无集中日志审计（ELK 有日志，但没有审计规则）
- root 单点，无堡垒机
- 备份与业务同机，无异地

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 五层方案完整论述、每层威胁建模 | [`08-design/全域安全防护方案.md`](../08-design/全域安全防护方案.md) |
| 凭据怎么脱敏、泄露了怎么处置 | [`08-design/凭据与泄露审计.md`](../08-design/凭据与泄露审计.md) |
| 新组件上线前的安全检查清单 | [`03-usage/security-使用手册.md`](../03-usage/security-使用手册.md) |
