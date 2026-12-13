---
title: ArgoCD 回退
service: argocd
type: rollback
env: [all]
version: v3.6.6
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/argocd/
  - manifests/argocd-zh/
  - scripts/argocd/
---

# ArgoCD 回退

> 本环境的 ArgoCD 是**原生 manifest 部署**（`kubectl apply -f manifests/argocd/`），不是 Helm release。
> 所以没有 `helm rollback` 可用，回退只有三条路：`kubectl rollout undo`、改回旧镜像 tag、git revert 后重放清单。
>
> 当前版本：`quay.io/argoproj/argocd:v3.6.6`，命名空间 `argocd`，8 个工作负载（7 Deploy + 1 StatefulSet）。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 影响面 |
|---|---|---|---|
| 升级后 UI 打不开 / 登录循环 | 3.1 A：回退 `argocd-server` 镜像 | 2 min | 控制台不可用期间 GitOps 同步暂停 |
| 升级后 sync 全部失败、diff 异常 | 3.1 A：回退 `argocd-application-controller` + `repo-server` | 3 min | 所有 Application 暂停同步 |
| 某次 sync 把生产改坏了 | 3.1 D：`argocd app rollback <app> <history-id>` | 1 min | 仅该 Application |
| 误改了 `manifests/argocd/` 清单 | 3.3：`git revert` + 重新 apply | 5 min | 全控制面滚动 |
| 升级跨大版本（2.x → 3.x）后要降级 | **不建议**，见第 5 节 | — | 需先导出全部 Application |

**先判断一件事**：坏的是「ArgoCD 自己」还是「ArgoCD 同步下去的业务」。
前者回退控制面，后者用 `argocd app rollback`，别搞反——回退控制面不会修复已经被 sync 坏的业务资源。

## 2. 回退前快照

回退动作本身会覆盖当前状态，先留证据：

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /root/backup/argocd-$TS

# 1) 工作负载与镜像现状（回退要参照这里的 tag）
kubectl -n argocd get deploy,sts -o yaml > /root/backup/argocd-$TS/workloads.yaml
kubectl -n argocd get deploy,sts -o custom-columns='KIND:.kind,NAME:.metadata.name,IMG:.spec.template.spec.containers[0].image' --no-headers \
  > /root/backup/argocd-$TS/images.txt

# 2) 配置与凭据
kubectl -n argocd get cm,secret -o yaml > /root/backup/argocd-$TS/config.yaml

# 3) Application / AppProject 全量导出（这是 ArgoCD 的"业务数据"）
argocd app list -o yaml   > /root/backup/argocd-$TS/apps.yaml
argocd proj list -o yaml  > /root/backup/argocd-$TS/projects.yaml

# 4) 当前事件，用于事后定根因
kubectl -n argocd get events --sort-by=.lastTimestamp | tail -50 > /root/backup/argocd-$TS/events.txt
```

判据：`images.txt` 里能看全 8 个组件的 tag，`apps.yaml` 非空。

## 3. 回退步骤

### 3.1 应用层回退

**A. 回到上一个 ReplicaSet（最快，前提是镜像 tag 是显式版本）**

```bash
kubectl -n argocd rollout undo deploy/argocd-server
kubectl -n argocd rollout undo deploy/argocd-repo-server
kubectl -n argocd rollout undo sts/argocd-application-controller

kubectl -n argocd rollout status deploy/argocd-server --timeout=180s
kubectl -n argocd rollout status sts/argocd-application-controller --timeout=180s
```

注意：`rollout undo` 只能退一级。如果升级后又改过 ConfigMap 触发过滚动，history 里可能已经是新版本，先确认：

```bash
kubectl -n argocd rollout history deploy/argocd-server
```

**B. 显式指定旧镜像（history 被冲掉时用这条）**

```bash
# 把 v3.5.4 换成快照 images.txt 里记录的上一版本
kubectl -n argocd set image deploy/argocd-server argocd=quay.io/argoproj/argocd:v3.5.4
kubectl -n argocd set image deploy/argocd-repo-server argocd=quay.io/argoproj/argocd:v3.5.4
kubectl -n argocd set image deploy/argocd-applicationset-controller argocd=quay.io/argoproj/argocd:v3.5.4
kubectl -n argocd set image deploy/argocd-dex-server dex=ghcr.io/dexidp/dex:v2.41.1
kubectl -n argocd set image sts/argocd-application-controller argocd=quay.io/argoproj/argocd:v3.5.4
```

> `argument` 名（`argocd` / `dex` / `redis`）用 `kubectl -n argocd get deploy argocd-server -o jsonpath='{.spec.template.spec.containers[*].name}'` 确认，别猜。

**C. 清单回退（改错了 manifests）**

```bash
cd /root/cicd && git log --oneline -10 -- manifests/argocd/
git revert <坏提交>
git push origin main
kubectl apply -f manifests/argocd/
kubectl apply -f manifests/argocd-zh/
```

**D. 单个 Application 回退（业务被 sync 坏）**

```bash
argocd app history demo-prod              # 看历史 revision
argocd app rollback demo-prod 12          # 回到第 12 次
argocd app wait demo-prod --health --timeout 300
```

若 Application 开了 `selfHeal`，回退后 Git 里的期望状态仍是新的，**下一次 sync 会把回退覆盖掉**。正确顺序是：先 `argocd app set <app> --sync-policy none` → rollback → 修 Git 里的清单 → 恢复 sync policy。

### 3.2 数据层回退

ArgoCD 没有自己的数据库，状态分三处：

| 数据 | 位置 | 回退方式 |
|---|---|---|
| Application / AppProject | `argocd` 命名空间的 Secret（`argocd-application-controller` 与 `applications.argoproj.io` 相关） | 用 2 节导出的 `apps.yaml` 重新 `kubectl apply -f` |
| 集群连接信息 | Secret `argocd-cluster-*` | 随 config.yaml 一起恢复 |
| 本地缓存的 git 仓库 | `argocd-repo-server` 的 emptyDir | 无需处理，重启自动重建 |

```bash
# 仅当 Application 丢失时执行
kubectl apply -f /root/backup/argocd-$TS/apps.yaml
kubectl apply -f /root/backup/argocd-$TS/projects.yaml
```

### 3.3 配置回退

```bash
# ConfigMap 回退（argocd-cm / argocd-rbac-cm / argocd-cmd-params-cm）
kubectl apply -f /root/backup/argocd-$TS/config.yaml

# 改完必须重启 server 与 controller 让配置生效
kubectl -n argocd rollout restart deploy/argocd-server
kubectl -n argocd rollout restart sts/argocd-application-controller
```

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| 全部 Pod 就绪 | `kubectl -n argocd get pods` | 8 个 Running，READY 全满 |
| 版本正确 | `argocd version --short` | Server 与 CLI 都是目标版本 |
| Application 数量 | `argocd app list \| wc -l` | 与 `apps.yaml` 条数一致 |
| 同步能力 | `argocd app sync <任一无害 app> --dry-run` | 能正常 diff，不报认证/权限错 |
| UI 可登录 | 浏览器访问 `https://argocd.corp.local` | 能进，且 Application 卡片状态正常 |
| 通知通道 | `kubectl -n argocd logs deploy/argocd-notifications-controller --tail=50` | 无持续报错 |

## 5. 不可逆点（必读）

1. **CRD 不会跟着降级。** `applications.argoproj.io` 等 CRD 由升级时的 `kubectl apply` 更新，降级镜像时 CRD 仍是新版本。K8s 不支持 CRD 降级，只能保留新版——通常向后兼容（旧 controller 忽略新增字段），但如果新版给某字段加了 `required` 校验，旧 controller 写入会失败。
2. **跨大版本（2.x ↔ 3.x）降级风险高。** 3.x 改了 Application 的存储与 sharding 机制，降回 2.x 前必须先全量导出 `apps.yaml`，降级后逐条重建，不能指望数据无缝。
3. **`selfHeal` 会让回退白做。** 见 3.1 D 的顺序说明。
4. **Redis 里的缓存不可回退也不需回退。** 重启即重建，不要试图备份它。

## 6. 回退后必须做的事

- 在对应 upgrade 文档（`../04-upgrade/ArgoCD-3.6.6升级.md`）末尾补一行「已于 <时间> 回退至 <版本>，原因：<一句话>」
- 把本次故障现象补进 `../06-runbook/` 的排障路径（若目录不存在则补到 `../08-design/GitOps与ArgoCD.md` 的「已知坑」）
- 若因 CRD 不兼容导致无法降级，结论改为前滚修复，并在这里记录「本次为不可回退事件」
