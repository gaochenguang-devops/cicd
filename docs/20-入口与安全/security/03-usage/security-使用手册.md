---
title: security 使用手册
service: security
type: usage
env: [dev, test, prod]
version: n/a
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/gateway/
---

# security 使用手册

> 这份手册不讲理论，只给三件事：**怎么查当前状态**、**新组件上线要过哪些关**、**发现凭据泄露怎么处置**。

## 1. 开始之前

```bash
cd ~/cicd
python scripts/secrets/scan.py --only secret         # 期望：0 处
pwsh -NoProfile -File scripts/docs/71-docs-audit.ps1 -Brief   # 期望：ERROR 0 / WARN 0
kubectl get pod -A | grep -c Running                 # 心里有个数
```

**判据**：两条扫描都干净。任一有输出，先处理再往下看。

## 2. 第一次上手：10 分钟给全环境做一次体检

按五层逐层查，每层一条命令。

### 第 ① 层 入口

```bash
# 每个站点都应该是 401（有 Basic Auth）或 302（跳 SSO），绝不能直接 200 出内容
for d in jenkins harbor argocd grafana rancher kiali longhorn kibana prometheus; do
  printf '%-14s %s\n' "$d" "$(curl -sk -o /dev/null -w '%{http_code}' https://$d.corp.local/)"
done
```

**判读**：

| 码 | 含义 | 是否合格 |
|---|---|---|
| 401 | 网关 Basic Auth 生效 | 合格 |
| 302 | 跳 Keycloak 登录 | 合格 |
| 200 | 直接出页面 | **不合格**，该站点缺鉴权 |
| 000 | 不通 | 单独排查（可能是服务挂了，不是安全问题） |

### 第 ② 层 身份

```bash
podman ps --format '{{.Names}}' | grep openldap      # 目录服务在跑
curl -sk -o /dev/null -w '%{http_code}\n' https://keycloak.corp.local/realms/corp
```

**判据**：`openldap` 在跑，`realms/corp` 返回 200。

再看有没有「本地账号绕过 SSO」的组件：

```bash
kubectl -n grafana get deploy grafana -o yaml | grep -i 'GF_AUTH_ANONYMOUS\|GF_AUTH_BASIC' 
```

`GF_AUTH_ANONYMOUS_ENABLED: true` 意味着谁都能看 Grafana，这是已知取舍（内网 + 网关 Basic Auth 兜底）。

### 第 ③ 层 镜像

```bash
# Harbor 里 Critical 漏洞的镜像
curl -sk -u admin:$HARBOR_ADMIN_PASS \
  'https://harbor.corp.local/api/v2.0/projects?page_size=50' | jq -r '.[].name'
```

逐个仓库看扫描结果：

```bash
curl -sk -u admin:$HARBOR_ADMIN_PASS \
  "https://harbor.corp.local/api/v2.0/projects/apps/repositories/maven-demo/artifacts?with_scan_overview=true&page_size=5" \
  | jq -r '.[] | "\(.tags[0].name)  critical=\(.scan_overview["application/vnd.security.vulnerability.report; version=1.1"].summary.summary.critical // 0)"'
```

**判据**：没有 `critical > 0`。有就先在流水线里拦住，再安排升级。

### 第 ④ 层 运行时

```bash
# 以 root 运行的 Pod（排除系统组件）
kubectl get pod -A -o json | jq -r '.items[] | select(.spec.securityContext.runAsNonRoot != true) | "\(.metadata.namespace)/\(.metadata.name)"' | grep -vE 'kube-system|longhorn-system|metallb-system|cert-manager' | head -20

# 没设 resources limits 的容器
kubectl get pod -A -o json | jq -r '.items[] | .metadata.namespace as $ns | .metadata.name as $n | .spec.containers[] | select(.resources.limits == null) | "\($ns)/\($n)"' | head -20
```

**判据**：业务命名空间里，非 root + 有 limits 的比例越高越好。当前环境约 60% 的组件有完整 limits，这是已知欠账。

### 第 ⑤ 层 凭据

```bash
git grep -c -F -- "password" -- ':!*.md' ':!*.example' | head     # 看有没有可疑
python scripts/secrets/scan.py --only secret                       # 权威结论
git log --all --oneline | wc -l                                    # 历史规模
```

**判据**：`scan.py` 输出 0。它同时扫当前树和全部历史。

### 体检结论怎么记

```bash
cat > /tmp/security-check-$(date +%F).md <<'EOF'
| 层 | 检查项 | 结果 |
|---|---|---|
| ① 入口 | 站点无鉴权数 | 0 |
| ② 身份 | Keycloak + LDAP 可用 | 是 |
| ③ 镜像 | Critical > 0 的镜像数 | 0 |
| ④ 运行时 | 业务 Pod 非 root 比例 | 60% |
| ⑤ 凭据 | 明文数 | 0 |
EOF
```

## 3. 日常任务

### 任务 A：新组件上线的安全清单（8 项，缺一不可）

| # | 检查 | 怎么做 |
|---|---|---|
| 1 | 有域名走 gateway，不直接 NodePort | 清单里 `type: ClusterIP`，gateway 加 server 块 |
| 2 | 站点有鉴权 | Basic Auth 或 SSO，**不能裸奔** |
| 3 | 证书 SAN 覆盖域名 | `openssl x509 -text \| grep Alternative` |
| 4 | 镜像来自 Harbor，非 `latest` | 用 tag + digest |
| 5 | Trivy 扫描 Critical=0 | Harbor 里看报告 |
| 6 | 容器非 root | `securityContext.runAsUser` |
| 7 | 设了 resources limits | requests + limits 都写 |
| 8 | 凭据走 Secret，不进 Git | `scan.py` 过一遍 |

### 任务 B：发现某个镜像 Critical 漏洞

```bash
# ① 确认漏洞详情
curl -sk -u admin:$HARBOR_ADMIN_PASS \
  "https://harbor.corp.local/api/v2.0/projects/<项目>/repositories/<仓库>/artifacts/<tag>?with_scan_overview=true" \
  | jq '.scan_overview["application/vnd.security.vulnerability.report; version=1.1"].summary'

# ② 判断能不能升版（去上游看有没有修复版本）
# ③ 升级后在流水线重跑，门禁自动校验
```

**处置优先级**：Critical 且有可用修复 → 立刻升；Critical 无修复 → 评估暴露面（是否公网可达、是否处理敏感数据），必要时下线。

### 任务 C：凭据泄露处置（发现 `scan.py` 报警）

**顺序不能错**，因为「删文件」不解决问题（历史里还在）。

```bash
# ① 先确认泄露的是什么、哪次提交引入
python scripts/secrets/scan.py --only secret
git log --all -S '<泄露的值>' --oneline

# ② 立即轮换该凭据（这是唯一真正有效的动作）
#    改密码 → 更新 .env → 更新所有引用它的 Secret

# ③ 清理历史（重写全部提交）
python -m git_filter_repo --replace-text .tmp/replace-rules.txt --force
git remote add origin <url>        # filter-repo 会移除 remote
git push --force origin main
```

**注意**：`git filter-repo` 会重写所有 commit hash，所有协作者必须重新 clone。执行前先 `robocopy` 备份整个仓库。

**如果只是刚 commit 还没 push**：`git commit --amend` 或 `git reset --soft HEAD~1` 改完重提，不用动历史。

### 任务 D：给一个站点加 IP 白名单

gateway 的 server 块里加：

```nginx
allow 192.168.200.0/24;
deny  all;
```

然后 `nginx -t` + `nginx -s reload`（见 `gateway/03-usage`）。

**适用**：`longhorn`、`kiali`、`argocd` 这类不该被所有人看到的管理台。

### 任务 E：定期审计（建议每月一次）

```bash
cd ~/cicd
git pull
python scripts/secrets/scan.py --only secret
pwsh -NoProfile -File scripts/docs/71-docs-audit.ps1 -Brief
kubectl get pod -A | grep -vE 'Running|Completed'      # 异常 Pod
df -h / /backup | tail -2                              # 磁盘
```

**产出**：一条结论 + 待办清单。没有待办也要留一条记录，否则「上次什么时候查的」会变成谜。

## 4. 权限与角色

| 身份 | 能做什么 |
|---|---|
| root | 全部，包括改所有人的权限 |
| 业务用户（LDAP） | 只能登录被授权的应用 |
| 无账号者 | 只能看到 gateway 的 401 |

**当前没有「安全管理员」这个独立角色**——权限全在 root 手里，这是最大的结构性风险。

## 5. 三条红线

1. **不要把口令写进文档「临时占位」然后忘了改**。`scan.py` 会拦，但它是正则匹配，改个大小写就漏了。规则是：文档里只允许 `${VAR}` / `__VAR__`。
2. **不要用 `latest` tag 部署**。扫描结果对不上具体版本，回退也无从谈起。
3. **不要在没备份的情况下跑 `git filter-repo`**。它是破坏性重写，中途失败会留下半成品仓库。

## 6. 我卡住了去哪查

| 卡在哪 | 去哪 |
|---|---|
| 不理解五层模型的威胁建模 | [`08-design/全域安全防护方案.md`](../08-design/全域安全防护方案.md) |
| 凭据脱敏的具体规则、脚本怎么用 | [`08-design/凭据与泄露审计.md`](../08-design/凭据与泄露审计.md) |
| 网关鉴权怎么配 | [`../../20-入口与安全/gateway/03-usage/gateway-使用手册.md`](../../../20-入口与安全/gateway/03-usage/gateway-使用手册.md) |
| Trivy 门禁怎么在流水线里生效 | [`../../../30-交付流水线/jenkins/08-design/流水线安全与构建监控.md`](../../../30-交付流水线/jenkins/08-design/流水线安全与构建监控.md) |
