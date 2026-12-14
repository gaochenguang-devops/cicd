---
title: 发布运维手册
service: release
type: ops
env: [dev, test, prod]
version: v1
status: active
owner: Morning
updated: 2026-12-14
paths: artifacts/, pipeline/
---

# 发布运维手册

> 这是一个**跨产品的虚拟服务**：它不部署任何进程，管的是"一次发布从 tag 到上线再到可回滚"的全过程。所有组件都在这条链上，任何一环断了都表现为"发不上去"。

## 1. 发布链路（记住这张表就够了）

| # | 环节 | 谁执行 | 失败症状 | 卡住先看 |
| --- | --- | --- | --- | --- |
| 1 | 打 tag 并 push | 开发 | 推送被拒 | `git log --tags` / 分支保护 |
| 2 | webhook 触发 | GitLab → Jenkins | Jenkins 没反应 | GitLab webhook 最近投递记录 |
| 3 | 拉代码 + 单测 + 编译 | Jenkins | 编译失败 | Console Output |
| 4 | 打包 | Jenkins（Maven） | jar 缺依赖 | `~/.m2` 缓存 / 私服地址 |
| 5 | Sonar 门禁 | SonarQube | 卡在 `waitForQualityGate` | Sonar 是否 UP、token 是否有效 |
| 6 | 构建镜像 | Kaniko | 基础镜像拉不到 | Harbor 凭据 / 网络 |
| 7 | 推 Harbor | Harbor | push 413/401 | 网关体积上限 / regcred |
| 8 | Trivy 漏扫 | Harbor | 扫描 pending | jobservice |
| 9 | 生产审批 | 人（platform-admins） | 一直等 | 审批邮件 / Jenkins 审批页 |
| 10 | 部署 | Helm | Pod 起不来 | `kubectl describe pod` |
| 11 | 部署后校验 | Jenkins | 自动回滚触发 | 副本数 / `/healthz` |
| 12 | 制品打包归档 | Jenkins | 包不完整 | `release/` 目录结构 + md5 |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 最近一次发布是否成功 | Jenkins → `maven-demo-pipeline` → Last Success | 24 小时内有（有发版时） | 看 Console Output |
| 2 | 生产应用版本 | `kubectl -n prod-app get deploy maven-demo -o jsonpath='{.spec.template.spec.containers[0].image}'` | 与最近 tag 一致 | 不一致说明部署没跑完 |
| 3 | 副本与健康 | `kubectl -n prod-app get pod` | 全 Running，`/healthz` 200 | 见 §5 |
| 4 | 制品包可下载 | 打开 `https://gitlab.corp.local/` 对应 release 目录 | 能下载 | 见 §4 |
| 5 | 制品 md5 | 下载后 `md5sum -c md5sum.txt` | 全部 OK | 包损坏，重新打包 |
| 6 | ArgoCD 未漂移 | `kubectl -n argocd get application` | Synced/Healthy | 见 `argocd/10-运维/` |

## 3. 制品包规范（交付物长什么样）

```
release/
├── bin/
│   └── myapp                  # 可执行文件（二进制部署用）
├── docs/
│   ├── README.md              # 说明文档
│   ├── install.md             # 安装教程（覆盖二进制/docker/k8s/helm）
│   ├── upgrade.md             # 升级教程
│   └── rollback.md            # 回退教程
├── manifest.txt               # 制品清单（文件 × 版本 × 大小）
└── md5sum.txt                 # 全量校验
```

**硬性要求**：

| 项 | 要求 |
| --- | --- |
| 版本号 | **tag + commit short hash**，不带 Jenkins 构建号 |
| 文档覆盖 | 安装/升级/回退 三份都要有，且每种部署方式（二进制/docker/k8s/helm）都要写 |
| 脚本 | 安装、升级、回退脚本随包；脚本里口令用占位符 |
| 下载地址 | `https://gitlab.corp.local/`（**不用 IP**） |
| 校验 | `md5sum.txt` 必须覆盖 `bin/` 与 `docs/` 全部文件 |

## 4. 制品归档与下载

```bash
# Jenkins 侧打完包后：上传到 GitLab 的 release 目录
# 产物路径示例
release/maven-demo/1.0.66-1125220f4d83/maven-demo-1.0.66-1125220f4d83.tar.gz

# 校验（下载方做）
tar xzf <包>.tar.gz && cd release && md5sum -c md5sum.txt
```

下载入口：`https://gitlab.corp.local/` → 对应项目 → 仓库文件 / Release 页。**不要用 `192.168.200.12` 这个 IP**（NodePort 已关，IP 地址也不该出现在交付物里）。

## 5. 部署后校验与自动回滚

Jenkins 部署后固定做三件事：

```bash
kubectl -n prod-app rollout status deploy/maven-demo --timeout=120s
kubectl -n prod-app get pod -l app=maven-demo
curl -s -o /dev/null -w '%{http_code}' http://<svc>:8080/healthz   # 期望 200
```

任一失败 → 自动 `helm rollback` 到上一版。**回滚成功也要人工确认版本号**，因为 Helm 的 revision 与业务版本不是一回事。

## 6. 发布窗口与冻结

| 场景 | 规则 |
| --- | --- |
| 日常发布 | 工作时间，提前在群里说一句 |
| 周五 17:00 后 | 不建议发生产（出问题没人配合） |
| 冻结期（大促/审计/演示前） | 只允许 hotfix，且要走双人审批 |
| 冻结解除 | 由 owner 在群里宣布，并记录到 `06-排障/发布冻结与基线操作手册.md` |

## 7. 基线（出大事时的"回到某个已知好状态"）

```bash
# 记录当前线上镜像与副本，作为基线
kubectl -n prod-app get deploy -o yaml > baseline-prod-$(date +%F).yaml

# 记录 Helm release 状态
helm -n prod-app list
helm -n prod-app history maven-demo
```

基线文件跟着制品包一起归档，别只留在本地。

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每次发布 | 走完 §1 的 12 环，保留 Console Output 与制品包 |
| 每周 | 核对线上版本与最近 tag；清理失败的构建 |
| 每月 | 校验历史制品包的 md5（抽查 3 个）；更新基线文件 |
| 每季 | 演练一次"从制品包重新部署"（验证包是自包含的） |

## 9. 变更与回退

- 发布流程变更：改 `pipeline/` 里的 Jenkinsfile / 共享库，先在 dev 环境验证
- 回退：应用级 `helm rollback`；版本级用制品包里的 `rollback.md`
- 详见 `06-排障/部署与回滚.md`

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| push tag 后没触发 | GitLab → Settings → Webhooks → Recent Deliveries | webhook 失效 / Jenkins 地址变了 |
| 卡在质量门禁 | Sonar `/api/system/status` | Sonar 挂了 / token 过期 |
| 镜像推不上去 | `kubectl -n harbor logs deploy/harbor-core` | 存储满 / 体积超网关上限 |
| 部署成功但版本没变 | `kubectl -n prod-app get deploy -o jsonpath='{..image}'` | tag 用了 latest，或 Helm values 没更新 |
| 包下载 404 | GitLab 项目文件树 | 上传路径不对 / 项目权限 |