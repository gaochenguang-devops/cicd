---
title: Jenkins 回退
service: jenkins
type: rollback
env: [all]
version: 2.592-jdk25
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/jenkins/
  - scripts/jenkins/
---

# Jenkins 回退

> 本环境 Jenkins：`jenkins` 命名空间，单副本 Deployment（`strategy: Recreate`），
> 镜像 `harbor.corp.local/library/jenkins:2.592-jdk25`，数据在 PVC `jenkins-home`（10Gi，后端为宿主机 `/data/jenkins`）。
>
> **回退 Jenkins 的难点不在镜像，在于 `JENKINS_HOME` 里的插件与配置。** 镜像降级 30 秒能做完，
> 但插件升级是单向的，必须靠备份整体回滚。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 数据影响 |
|---|---|---|---|
| 新版本启动失败 / 页面 500 | 3.1 A：镜像回退 | 3 min | 无（PVC 不动） |
| 升级后流水线大面积失败，怀疑插件不兼容 | 3.1 A + 3.2 B：镜像 + `plugins/` 一起回滚 | 15 min | 回退窗口内的构建记录可能丢 |
| JCasC 改错导致登录/权限异常 | 3.3：ConfigMap 回退 + reload | 5 min | 无 |
| 升级后 JCasC 被新版覆盖写坏 | 3.2 B：全量恢复 PVC | 20 min | 回退后新增的 job 变更丢失 |
| JDK 25 下某插件彻底不兼容 | 3.1 A，同时把 agent 镜像换回 jdk21 | 10 min | 无 |

**先分清两层**：镜像层（可快速回退）和 `JENKINS_HOME` 层（插件/配置/任务，回退代价大）。
只回镜像不回插件，经常出现「版本对了但插件全红」——因为插件目录里躺的是新版本 jar。

## 2. 回退前快照

Jenkins 的回退高度依赖事前备份，**每次升级前必须做**：

```bash
TS=$(date +%Y%m%d-%H%M%S)

# 1) 停写：先缩到 0，保证 tar 时文件不变
kubectl -n jenkins scale deploy/jenkins --replicas=0
kubectl -n jenkins wait --for=delete pod -l app=jenkins --timeout=180s

# 2) 宿主机上整目录打包（/data/jenkins 是 PV 的实际路径）
tar czf /root/backup/jenkins-home-$TS.tgz -C /data jenkins

# 3) 校验包可用（能列出顶层条目即基本完整）
tar tzf /root/backup/jenkins-home-$TS.tgz | head -5
ls -lh /root/backup/jenkins-home-$TS.tgz

# 4) 记录当前镜像和插件清单
kubectl -n jenkins get deploy jenkins -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
ls /data/jenkins/plugins/*.jpi | xargs -n1 basename > /root/backup/jenkins-plugins-$TS.txt
```

然后恢复副本：

```bash
kubectl -n jenkins scale deploy/jenkins --replicas=1
kubectl -n jenkins rollout status deploy/jenkins --timeout=300s
```

> 目录体积参考：`/data/jenkins` 约 2–4 GB（含构建历史），打包 3–5 分钟，压缩后约 1 GB。
> 磁盘不足时至少备份 `config.xml`、`jobs/`、`plugins/`、`users/`、`credentials.xml`、`secrets/` 六项。

## 3. 回退步骤

### 3.1 应用层回退

**A. 镜像回退**

```bash
# 确认 Harbor 里还有旧 tag，没有就先从备份机推回来
curl -s -u "$HARBOR_ADMIN_USER:$HARBOR_ADMIN_PASS" \
  "https://harbor.corp.local/api/v2.0/projects/library/repositories/jenkins/artifacts?page_size=50" \
  | grep -o '"name":"[^"]*"' | head -10

kubectl -n jenkins set image deploy/jenkins \
  jenkins=harbor.corp.local/library/jenkins:2.580.3-jdk21

kubectl -n jenkins rollout status deploy/jenkins --timeout=300s
```

**B. 回退 agent 镜像（JDK 一起降）**

```bash
# JCasC 里的 agent 镜像定义在 ConfigMap jenkins.yaml 的 clouds[0]
kubectl -n jenkins get cm jenkins-config -o yaml | grep -n 'jenkins-agent'
# 改回 jdk21 版本后 apply，再 reload
kubectl -n jenkins apply -f manifests/jenkins/00-base.yaml
```

**C. 整个 Deployment 回到上一个 ReplicaSet**

```bash
kubectl -n jenkins rollout undo deploy/jenkins
kubectl -n jenkins rollout status deploy/jenkins --timeout=300s
```

`Recreate` 策略下这一步会有 1–2 分钟完全不可用，属预期。

### 3.2 数据层回退

**A. 只回插件（最常见）**

```bash
kubectl -n jenkins scale deploy/jenkins --replicas=0
kubectl -n jenkins wait --for=delete pod -l app=jenkins --timeout=180s

cd /data/jenkins
mkdir -p /root/backup/plugins-broken-$(date +%s)
mv plugins /root/backup/plugins-broken-$(date +%s)/

# 从备份包里只取 plugins 目录
tar xzf /root/backup/jenkins-home-<TS>.tgz -C /tmp jenkins/plugins
mv /tmp/jenkins/plugins /data/jenkins/plugins
chown -R 1000:1000 /data/jenkins/plugins

kubectl -n jenkins scale deploy/jenkins --replicas=1
```

**B. 全量恢复 `JENKINS_HOME`（插件 + 配置 + 任务全回滚）**

```bash
kubectl -n jenkins scale deploy/jenkins --replicas=0
kubectl -n jenkins wait --for=delete pod -l app=jenkins --timeout=180s

mv /data/jenkins /data/jenkins.broken-$(date +%s)
tar xzf /root/backup/jenkins-home-<TS>.tgz -C /data
chown -R 1000:1000 /data/jenkins

kubectl -n jenkins scale deploy/jenkins --replicas=1
kubectl -n jenkins rollout status deploy/jenkins --timeout=600s
```

判据：Pod 起来后 `kubectl -n jenkins logs deploy/jenkins --tail=80` 里出现 `Jenkins is fully up and running`。

### 3.3 配置回退（JCasC）

```bash
# 从 git 取回上一版 ConfigMap 定义
cd /root/cicd && git log --oneline -5 -- manifests/jenkins/
git checkout <上个好提交> -- manifests/jenkins/00-base.yaml
kubectl -n jenkins apply -f manifests/jenkins/00-base.yaml

# 热加载，不重启（需 configuration-as-code 插件）
POD=$(kubectl -n jenkins get pod -l app=jenkins -o jsonpath='{.items[0].metadata.name}')
kubectl -n jenkins exec $POD -- \
  curl -s -X POST -u "admin:$JENKINS_ADMIN_TOKEN" \
  http://localhost:8080/configuration-as-code/reload -o /dev/null -w '%{http_code}\n'
```

返回 `200` 为成功；`403` 说明 token 不对，`500` 看 `kubectl logs` 里的 JCasC 校验错误。

> 注意：JCasC 的 reload 只重放配置，**不会回退插件**。插件相关的问题必须走 3.2。

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| Pod 就绪 | `kubectl -n jenkins get pod,pvc` | 1/1 Running，PVC Bound |
| 启动完成 | `kubectl -n jenkins logs deploy/jenkins --tail=100` | 出现 `fully up and running` |
| 版本 | 页面右下角 / `curl -s http://jenkins:8080/api/json?tree=version` | 与回退目标一致 |
| 插件无报错 | 系统管理 → 插件管理 / `logs` 中 `Unable to load` | 无 |
| 任务完好 | `ls /data/jenkins/jobs \| wc -l` | 与备份清单条数一致 |
| 登录 | 浏览器走 Keycloak OIDC 登录 | 能进，组权限正确 |
| 流水线可跑 | 触发一个无害 job（如 `demo-maven` 的 dry-run） | 能排队并完成 |

## 5. 不可逆点（必读）

1. **插件升级不可逆。** 新版插件会把配置文件改写成新结构（典型：`workflow-cps`、`credentials`、`configuration-as-code`），旧版插件读不了。只降镜像不降插件，大概率启动即红。
2. **Jenkins 版本降级后 `JENKINS_HOME` 里的 `config.xml` 不保证兼容。** 新版写入的字段旧版会忽略或报校验错，最稳的还是「镜像 + 插件 + 配置」三者一起回到同一时间点。
3. **回退窗口内的构建记录会丢。** 从备份恢复意味着恢复点之后的新构建、新 job 变更都不存在，必须先业务确认可接受。
4. **凭证加密与 `JENKINS_HOME` 绑定。** `secrets/` 目录必须和备份一起恢复，单独换 PVC 会导致所有凭证无法解密，表现为「凭据存在但用不了」。

## 6. 回退后必须做的事

- 在 `../02-install/Jenkins部署.md` 的版本表里补一行「已于 <时间> 回退至 <版本>」
- 记录本次是「只回镜像」还是「全量回 PVC」，写清回退点时间戳
- 若因插件不兼容回退，把插件名与版本写进该文档的「已知坑」
- 24 小时内重做一次 `/data/jenkins` 备份，避免下一次升级仍无可靠基线
