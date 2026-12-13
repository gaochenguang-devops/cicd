---
title: Jenkins 使用手册
service: jenkins
type: usage
env: [dev, test, prod]
version: 2.592
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/jenkins/
---

# Jenkins 使用手册

> 主线是「**怎么发一版**」。这条路径走通了，其余操作都是它的变体。

## 1. 开始之前

```bash
kubectl -n jenkins get pod              # 1/1 Running
curl -sk -o /dev/null -w '%{http_code}\n' https://jenkins.corp.local/login    # 200
```

Web 登录：`https://jenkins.corp.local` → Keycloak 账号，或 `admin` + `.env` 的 `JENKINS_ADMIN_PASS`。

**三个前提**（缺一不可）：

| 前提 | 怎么确认 |
|---|---|
| GitLab webhook 只监听 tag | GitLab → 项目 → Settings → Webhooks → 勾选只有 `Tag push events` |
| Harbor robot 可用 | `curl -u 'robot$jenkins:<secret>' https://harbor.corp.local/v2/_catalog` 返回 200 |
| Sonar token 有效 | Jenkins 凭据 `sonar-token` 能登录 `https://sonar.corp.local` |

## 2. 第一次上手：发一版（约 3 分钟流水线 + 人工等待）

### 第 1 步：确认版本号规则

版本号 = `tag + commit sha8`，**不含构建号**。

```bash
git log -1 --format=%H | cut -c1-8      # 取前 8 位
git tag v1.0.10                          # tag 用 vX.Y.Z
```

**为什么要 sha**：同一个 tag 重跑时能产出同名制品（幂等），而出构建号会导致每次名字都变、无法对比。

### 第 2 步：打 tag 并推送

```bash
git tag -a v1.0.10 -m "release 1.0.10"
git push origin v1.0.10
```

**重要**：只推 tag，`push_events=false`，推分支不会触发。也别在 tag 后立刻再推代码——GitLab 的提交可见性有延迟，Jenkins 可能拉到旧 commit。

**看到什么**：约 10 秒后 Jenkins 首页 `demo-maven` 出现新的构建，正在跑。

### 第 3 步：盯 12 个阶段

点进构建 → `Console Output`。阶段顺序与「正常表现」：

| # | 阶段 | 正常输出 | 异常信号 |
|---|---|---|---|
| 1 | Checkout | `Checking out Revision ... (refs/tags/v1.0.10)` | `NullPointerException` → lightweight 又被打开了 |
| 2 | Unit Test | `Tests run: 8, Failures: 0` | 有 Failures 就停 |
| 3 | Compile & Package | `BUILD SUCCESS` | 依赖拉不到（Nexus） |
| 4 | Sonar Scan | `ANALYSIS SUCCESSFUL` + 质量门禁 `PASSED` | `FAILED` → 去 Sonar 看指标 |
| 5 | Build Image | `pushing manifest ... done` | Harbor 认证失败 |
| 6 | Trivy Gate | `Critical=0 High=9` 放行 | `Critical>0` 直接失败 |
| 7 | Deploy dev | `release "maven-demo" deployed` | K8s 权限不足 |
| 8 | Deploy test | 同上 | |
| 9 | **Prod Approval** | 邮件 + 控制台提示 `等待审批` | 不出现 → tag 判断没命中 |
| 10 | **Artifact Confirm ⏸** | 控制台框线大字 + `ok: '✅ 确认：生成并上传制品包'` | 30 分钟超时自动按 `BUILD_RELEASE` 兜底 |
| 11 | Build Release | `32 files, md5 ...` | 文件缺失 |
| 12 | Upload | `http=200` + Release 创建 | 422 `tag does not exist` |

**总耗时**：约 130 秒（不含人工等待）。

### 第 4 步：点确认（两个）

**生产审批**：邮件里点链接，或进构建页点 `Deploy to prod?` 的 `Proceed`。

**制品确认**：这一步的提示被刻意做得醒目——阶段名带 `⏸`、构建描述显示 `⏸ 等待制品确认`、控制台有框线大字。

```
╔══════════════════════════════════════════════╗
║  ⏸  是否生成并上传制品包？                    ║
║     镜像 + 文档 + 脚本 → GitLab Package       ║
╚══════════════════════════════════════════════╝
```

点 `✅ 确认：生成并上传制品包` 继续；点 `⏭ 跳过` 则不打包。

### 第 5 步：验证产物

```bash
# 镜像
curl -sk -u admin:$HARBOR_ADMIN_PASS \
  "https://harbor.corp.local/api/v2.0/projects/apps/repositories/maven-demo/artifacts?page_size=3" \
  | jq -r '.[].tags[].name'

# 制品包
curl -sk -u root:$GITLAB_PAT \
  "https://gitlab.corp.local/api/v4/projects/4/packages?package_type=generic" | jq -r '.[0] | "\(.name) \(.version)"'
```

**成功标志**：镜像 tag 是 `1.0.10-<sha8>`；制品包名 `maven-demo-1.0.10-<sha8>.tar.gz`。

**下载并校验**：

```bash
curl -skL -u root:$GITLAB_PAT -o pkg.tar.gz \
  "https://gitlab.corp.local/api/v4/projects/4/packages/generic/maven-demo/1.0.10-<sha8>/maven-demo-1.0.10-<sha8>.tar.gz"
tar tzf pkg.tar.gz | head
tar xzf pkg.tar.gz && cd maven-demo-* && md5sum -c md5sum.txt
```

**成功标志**：`md5sum -c` 全部 `OK`。

## 3. 日常任务

### 任务 A：只重跑失败的那一步

构建页 → 左侧阶段列表点失败的阶段 → `Restart from stage`。

**注意**：重跑会复用同一个 tag 与 sha，制品名不变（幂等），不会产生 `-1` `-2` 后缀。

### 任务 B：跳过测试紧急发版（不推荐，但要会）

Jenkinsfile 里通常有 `SKIP_TESTS` 参数。手动 `Build with Parameters` 勾选即可。

**代价**：Sonar 门禁仍会跑，但单测结果不计入。**只用于「测试环境验证某个修复」**，不要用在生产。

### 任务 C：手动触发（没有 tag 时）

`Build with Parameters` → 不填 `TAG` → 版本号退化为 `snapshot-<sha8>`。

**用途**：调试流水线本身。产物不能当正式版本。

### 任务 D：看某次构建用了哪些凭据

`构建页 → 左侧 Pipeline Steps` 或 `/manage/credentials/` 看凭据 ID 列表。

**不要在控制台输出里打印凭据**。如果看到 `****`，说明被 Jenkins 自动脱敏了，正常。

### 任务 E：加一个新的流水线 job

1. `New Item` → 名字 `demo-xxx` → 类型 `Pipeline`
2. `Pipeline` 段 → `Definition: Pipeline script from SCM`
3. SCM 选 Git，URL `https://gitlab.corp.local/root/xxx.git`，**Branch Specifier 填 `refs/tags/*`**
4. `Additional Behaviours` → **取消勾选 `Lightweight checkout`**
5. `Script Path: Jenkinsfile`

**两个必做项的原因**：

- `refs/tags/*`：只有 tag 触发，符合「不定时构建」的要求
- 关掉 lightweight：tag 下 `findRef` 会拿到通配符返回 null，触发 `GitSCMFileSystem` NPE

### 任务 F：共享库改了怎么让所有 job 生效

共享库是 `@Library('cicd-shared') _` 引入的，改完推到 main 后：

- 下次构建自动拉最新（如果配了 `Default version: main`）
- 已经缓存的要等 60~90 秒，或手动 `Manage Jenkins → Global Pipeline Libraries → 重新保存`

**症状**：「改了共享库但流水线还是老行为」→ 等 90 秒再试，或看控制台第一行的 `Loading library cicd-shared@<sha>`。

### 任务 G：制品包目录长什么样

```
maven-demo-1.0.10-<sha8>/
├── bin/
│   └── myapp                       # 可执行 jar 包装脚本
├── docs/
│   ├── README.md
│   ├── install.md
│   ├── upgrade.md
│   └── rollback.md
├── manifest.txt                    # 文件清单 + 镜像 digest + 版本
└── md5sum.txt                      # 每个文件的 md5
```

**验收**：`tar tzf` 能看到 30+ 文件；`manifest.txt` 里镜像地址与 Harbor 上的一致。

## 4. 权限与角色

| 角色 | 权限 |
|---|---|
| admin | 全部 |
| 开发（Keycloak 用户） | 只读 + 触发自己的 job |
| `ci-deployer` ServiceAccount | 只能操作 3 个业务命名空间的 Deployment/Service/Secret 读 |

**没有细粒度 job 权限**：所有登录用户能看所有 job。敏感 job 靠「不给凭据」来限制。

## 5. 三条红线

1. **不要用 `latest` 或 `main` 分支触发生产部署**。流水线的 `branchSpec` 已经限定 `refs/tags/*`，但手动改 job 配置会破坏这个约束。
2. **不要在有构建正在跑的时候 `rollout restart deploy/jenkins`**。单副本 `Recreate`，重启 = 中断所有构建，且被 SIGTERM 的构建会留 `ABORTED` 状态和 `.git` 锁。
3. **不要在 Jenkins 里改完 job 配置不回写 Jenkinsfile**。配置漂移后重新部署就丢，这类问题排查成本极高。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| tag 推了没反应 | GitLab webhook 的 `Recent Deliveries` | webhook 只开了 tag 事件 / token 不对 |
| 卡 `Waiting for next available executor` | `kubectl -n jenkins get pod \| grep agent` | agent 镜像拉不下来 / 资源不足 |
| `Tests run: 0` | 看 `mvn test` 的输出 | 测试没被扫到（路径/命名） |
| Sonar `Project not found` | `sonar-project.properties` 的 key | key 必须与 Sonar 上一致（`com.corp:maven-demo`） |
| 镜像 push 401 | `docker login` 用 robot 试一次 | robot secret 过期 |
| 制品上传 422 | `GET /projects/4/releases` 看 tag 是否存在 | Release 引用了不存在的 tag |
| 登录 500 | `kubectl -n jenkins logs deploy/jenkins \| grep -i oidc` | Keycloak client 回调不匹配 |

流水线设计见 [`08-design/Helm部署与八阶段流水线.md`](../08-design/Helm部署与八阶段流水线.md)，制品链路的完整实测见 [`../release/08-design/制品交付与端到端验收.md`](../../release/08-design/制品交付与端到端验收.md)。
