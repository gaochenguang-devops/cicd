---
title: Jenkins 2.592.x 线内升级
service: jenkins
type: upgrade
env: [dev, test, prod]
version: 2.592
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/jenkins/
---

# Jenkins 升级到 2.592.x

> 本文覆盖 **LTS 同一条线内的 patch 升级**（2.592 → 2.592.1 → 2.592.2 …）。
> 跨线升级（2.592 → 2.6xx）步骤相同，但「§2 破坏性变更」必须按上游 `changelog` 逐条补，不能照抄本文。
> 具体 patch 号不写死：执行时用 `docker image ls` 或 Harbor 里 `jenkins/jenkins` 的实际 tag 决定，版本必须写进 `§7 实测记录`。

## 1. 升级概览

| 项 | 当前（2026-12-13 实测） | 目标 |
|---|---|---|
| 组件版本 | `jenkins/jenkins:2.592-jdk25`（Jenkins 2.592，JDK 25） | `jenkins/jenkins:2.592.<patch>-jdk25` |
| 镜像 tag（含 digest） | 见 `kubectl -n jenkins get deploy jenkins -o jsonpath='{.spec.template.spec.containers[0].image}'` | 升级前先 `skopeo inspect` 拿 digest，写进记录 |
| 清单版本 | `manifests/jenkins/`，Deployment 单副本 `Recreate` | 同 |
| 存储 | PVC `jenkins-home` 10Gi → 宿主机 `/data/jenkins` | 不动 |
| 停机窗口 | — | **必须停机 2~5 分钟**（单副本 Recreate，无滚动） |

**为什么没有滚动升级**：`jenkins-home` 是 hostPath 单写卷，`strategy.type: Recreate` 是刻意的——两个 Pod 同时挂同一个 hostPath 会互相覆盖 `jobs/` 和 `plugins/`。所以每次升级都是一次真实中断。

## 2. 破坏性变更（必读）

Jenkins 升级的坑几乎都不在核心，而在 **`plugins/` 目录不随镜像走**：插件留在 PVC 上，核心版本变了，插件与核心的兼容矩阵就变了。三条必须记住：

1. **插件是新核心的旧插件，不是新插件的旧核心。**
   升级后如果按提示批量更新了插件，**回退镜像不会回退插件**。旧核心 (2.592) 加载新插件会直接 `Failed Startup`，容器起不来。所以 §3 必须备份 `plugins/`，§6 的回退要连插件一起恢复。
2. **JDK 大版本变了就不能原地升。**
   当前是 `-jdk25` 镜像。若目标 tag 换成 `-jdk21`（或反过来），`JENKINS_HOME` 里的 `jenkins.model.JenkinsLocationConfiguration` 和部分插件缓存会不兼容。跨 JDK 必须视为「迁移」而非「升级」：新建 PVC、迁移 job、重新装插件。
3. **`quietDown` 必须先做，且要等队列真空。**
   单副本 Recreate 会直接 kill 正在跑的流水线。容器被 SIGTERM 后 Jenkins 只有 30s 优雅期（Deployment `terminationGracePeriodSeconds`），跑不完的构建会留成 `ABORTED`，某些场景下 `.git` 锁文件残留，下次构建报 `Lock failed`。

上游 `changelog` 里要重点看的三类条目：`core` 的 plugin API 版本号（决定插件能不能加载）、`Remoting`/`agent` 协议变更（决定 K8s agent Pod 能不能连上）、`CLI` 协议变更（决定 `jenkins-cli` 脚本是否要改）。

## 3. 前置检查

全部通过才继续，任一失败停止。

```bash
# 0. 当前状态快照（留证据，回退时对照）
kubectl -n jenkins get deploy jenkins -o wide
kubectl -n jenkins get deploy jenkins -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
kubectl -n jenkins exec deploy/jenkins -- java -jar /usr/share/jenkins/jenkins.war --version 2>/dev/null | tail -1

# 1. 队列必须为空（判据：building 与 queue 都是 0）
kubectl -n jenkins exec deploy/jenkins -- sh -c \
  'curl -s -u admin:${JENKINS_ADMIN_PASS} http://localhost:8080/api/json?tree=jobs[name]{0}' >/dev/null && echo api-ok
curl -sk -u admin:${JENKINS_ADMIN_PASS} https://jenkins.corp.local/queue/api/json | grep -c '"id"' || echo "queue=0"

# 2. 备份 JENKINS_HOME（必须，体积约几百 MB，去掉 workspaces 和 builds 日志）
kubectl -n jenkins exec deploy/jenkins -- tar czf /tmp/jh-$(date +%Y%m%d-%H%M).tgz \
  -C /var/jenkins_home --exclude=workspace --exclude='jobs/*/builds/*/log' .
kubectl -n jenkins cp jenkins-$(kubectl -n jenkins get pod -l app=jenkins -o jsonpath='{.items[0].metadata.name}'):/tmp/jh-*.tgz ./jh-backup.tgz
ls -lh jh-backup.tgz     # 判据：> 50MB，且 tar tzf 能列出 config.xml plugins/

# 3. 目标镜像必须已经在本地镜像仓库可拉（避免升级时拉不到而卡在 ImagePullBackOff）
skopeo inspect --tls-verify=false docker://harbor.corp.local/library/jenkins:2.592.<patch>-jdk25 | grep -E '"Digest"|"Created"'

# 4. 记录插件清单（回退时逐条比对）
kubectl -n jenkins exec deploy/jenkins -- ls /var/jenkins_home/plugins > plugins-before.txt
wc -l plugins-before.txt
```

判据汇总：

| 检查 | 通过标准 |
|---|---|
| 队列 | `queue/api/json` 无 `"id"` 字段，且没有 `building` 的 job |
| 备份 | `jh-backup.tgz` 存在、>50MB、`tar tzf` 能看到 `config.xml` 与 `plugins/` |
| 镜像 | `skopeo inspect` 返回 digest，`Created` 是近 30 天内 |
| 插件清单 | `plugins-before.txt` 非空（本环境约 40~60 个插件） |

## 4. 升级步骤

### 4.1 进入静默（阻断新构建）

```bash
curl -sk -X POST -u admin:${JENKINS_ADMIN_PASS} https://jenkins.corp.local/quietDown
```

预期：返回 200。之后 Web UI 顶部出现黄色横幅「Jenkins is going to shut down」，GitLab webhook 触发的构建会排队但不执行。

注意：**要先停 GitLab 侧的 webhook 触发**，否则 tag 一推就排队，`quietDown` 反而挡不住。临时把 `hooks/3` 的 `tag_push_events` 置 false，或直接等 §4.2 的重启把它冲掉（重启后自动恢复）。

### 4.2 改镜像并重启

```bash
kubectl -n jenkins set image deploy/jenkins jenkins=harbor.corp.local/library/jenkins:2.592.<patch>-jdk25
kubectl -n jenkins rollout status deploy/jenkins --timeout=300s
```

预期：`deployment "jenkins" successfully rolled out`。Recreate 会先删旧 Pod 再起新的，中断约 60~120s（Jenkins 启动到 `Jenkins is fully up and running`）。

若卡在 `ImagePullBackOff`：说明镜像没推进 Harbor，或 Harbor 里的 tag 拼错。此时立即 `kubectl -n jenkins rollout undo deploy/jenkins` 回到旧镜像，再查 Harbor。

### 4.3 观察启动日志（关键 5 分钟）

```bash
kubectl -n jenkins logs -f deploy/jenkins | grep -Ei 'Started|Failed|WARN.*plugin|SEVERE'
```

预期最终出现：

```
INFO  jenkins.InitReactorRunner$1#onAttained: Completed initialization
... hudson.WebAppMain$3#run: Jenkins is fully up and running
```

**红旗**（出现任一，直接进 §6 回退，不要现场修）：

- `Failed Startup` / `AWTError` / `NoClassDefFoundError: jenkins/...`
- 大量 `Plugin ... failed to load` 且包含 `DetachedPlugin` 之外的条目
- 日志停在 `Loading job ...` 超过 3 分钟

### 4.4 解除静默

```bash
curl -sk -X POST -u admin:${JENKINS_ADMIN_PASS} https://jenkins.corp.local/cancelQuietDown
```

### 4.5 检查插件兼容（不批量更新，只记录）

打开 `https://jenkins.corp.local/manage/pluginManager/` ，看两处：

- 「Updates」页签里有没有标记 **`Incompatible`** 的插件——有就必须处理，否则下次重启会挂。
- 「Installed」页签排序后看 `Failed` 状态的条目数。

原则：**patch 升级不主动批量更新插件**。要更新就单独排一次窗口，并按 §3 重新备份（因为更新插件后就不可能再回到旧核心了）。

## 5. 升级后验证

| 检查项 | 命令 | 期望 | 实测 |
|---|---|---|---|
| 版本号 | `curl -sk https://jenkins.corp.local/api/json \| jq -r .version` | `2.592.<patch>` | 执行时回填 |
| 就绪 | `kubectl -n jenkins get pod` | `1/1 Running`，`RESTARTS 0` | |
| Job 数量 | `curl -sk https://jenkins.corp.local/api/json?tree=jobs[name] \| jq '.jobs\|length'` | 与升级前一致（本环境 31 个） | |
| 插件加载 | `kubectl -n jenkins logs deploy/jenkins \| grep -c 'failed to load'` | 0 | |
| 凭据可用 | Web UI → Manage Credentials → 随便展开一个 domain | 条目能列出，不报 `Unable to decrypt` | |
| 单条流水线跑通 | 手动触发 `demo-maven` 一次 | 8 阶段全绿，镜像推到 Harbor，ArgoCD 同步成功 | |
| K8s agent | 同上有 agent 阶段的任务 | agent Pod 正常创建、结束、清理 | |

`Unable to decrypt` 是最容易被忽略的失败：`credentials.xml` 用的是 `$JENKINS_HOME/secret.key` 加密，只要 PVC 没换就不会出现；一旦看到，说明挂错了卷，立刻停手。

## 6. 回退触发条件

出现以下任一情况，**立即回退，不要试图现场修**：

- 启动日志出现 `Failed Startup`，Pod 反复 `CrashLoopBackOff`（>2 次）
- `/login` 返回 5xx 持续 >3 分钟
- 插件 `Incompatible` 数量 >5，且其中含 `git`、`workflow-*`、`kubernetes`、`credentials` 四个核心插件
- 任何 `Unable to decrypt` / `jobs 目录为空`
- 升级后 30 分钟内流水线成功率 <50%，且失败原因都指向 Jenkins 自身（不是应用代码）

回退分两层，**顺序不能颠倒**：

```bash
# 第 1 层：镜像回退
kubectl -n jenkins rollout undo deploy/jenkins
kubectl -n jenkins rollout status deploy/jenkins --timeout=300s

# 第 2 层：插件与配置回退（只有第 1 层起不来时才做）
#   —— 因为新插件在旧核心上加载失败正是典型场景
kubectl -n jenkins scale deploy/jenkins --replicas=0
kubectl -n jenkins exec ... # 不可用，改用宿主机直接操作 hostPath
ssh root@192.168.200.12 'cd /data/jenkins && tar xzf /root/jh-backup.tgz --overwrite'
kubectl -n jenkins scale deploy/jenkins --replicas=1
```

注意第 2 层：`jenkins-home` 是 hostPath `/data/jenkins`，Pod 停机时可以在宿主机上直接解包，比 `kubectl cp` 可靠（`kubectl cp` 偶尔会因为 tar 版本差异丢文件）。

完整清单见 [`../05-rollback/Jenkins-回退.md`](../05-rollback/Jenkins-回退.md)。

## 7. 实测记录

| 项 | 值 |
|---|---|
| 执行时间 | 未执行（本文为 2.592.x 线的升级预案，基线数据于 2026-12-13 从集群采集） |
| 停机时长 | 预期 60~120s（Recreate + 启动） |
| 升级前版本 / digest | `jenkins/jenkins:2.592-jdk25`，启动日志实测 `Jenkins is fully up and running` |
| 升级后版本 / digest | 执行时回填 |
| 遗留问题 | 单副本无 HA，升级期间流水线全断；`nexus3:latest` 同类问题在 [Nexus README](../../nexus/README.md) 有记录 |

**执行后必须回填本表**，否则下一篇升级没有对照基线。
