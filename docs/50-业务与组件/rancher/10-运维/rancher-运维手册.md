---
title: Rancher 运维手册
service: rancher
type: ops
env: [dev, test]
version: v2.13.3
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/rancher/
---

# Rancher 运维手册

> 集群管理面：提供 Web UI、kubeconfig 分发、Fleet（GitOps）、Turtles（CAPI）。**它不是集群的必需组件**——Rancher 挂了不影响业务，但你会失去"图形化管集群"和多集群纳管能力。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| `cattle-system` 下的 Rancher 本体 | 集群本身（`kubernetes/`） |
| Fleet / Turtles / CAPI 的 CRD 与控制器 | 应用部署（ArgoCD / Helm） |
| kubeconfig 分发与用户 | 业务命名空间 |
| 汉化（zh-proxy / 语言包） | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 本体 | `kubectl -n cattle-system get pod` | `rancher-*` 1/1（可能多副本） | 启动慢，给足 3 分钟 |
| 2 | 页面 | `curl -sk -o /dev/null -w '%{http_code}' https://rancher.corp.local/` | 200 | 502 = 本体或代理挂 |
| 3 | Fleet | `kubectl -n cattle-fleet-system get pod` | 全 Running | Fleet 挂 = GitOps 停 |
| 4 | 集群注册 | UI → Cluster Management | `local` 集群 `Active` | NotReady = 连不上 apiserver |
| 5 | 清理 Job | `kubectl -n fleet-default get job` | 只有 1 个，且 Completed | **堆积多个 Completed 是正常现象**，见 §4 |
| 6 | 内存 | `kubectl -n cattle-system top pod` | 约 1.1 GiB | 持续涨 = 缓存或 CRD 太多 |

## 3. 组件职责

| 组件 | 作用 | 挂了什么症状 |
| --- | --- | --- |
| `rancher` | UI + API | 页面打不开 |
| `cattle-fleet-*` | GitOps（Fleet） | 仓库同步停 |
| `rancher-turtles` | CAPI 集成 | 集群创建/纳管失败 |
| `rancher-webhook` | 准入校验 | 创建 CR 报错 |

## 4. 那个"3 个 Completed 的 Pod"是什么

`fleet-default` 里有个 `rke2-machineconfig-cleanup-cronjob-*`，是 Rancher Fleet 的**定时清理任务**，每轮跑完留下一个 `Completed` 的 Pod。

- 它不是故障，不影响任何功能
- 会持续累积，需要定期清：

```bash
kubectl -n fleet-default delete job --field-selector status.successful=1
```

> 如果看到 `kubectl get pod -A | grep -v Running` 有 3 个 Completed，**就是它们**，别当成异常。

## 5. 常用操作

```bash
# 取 kubeconfig（UI 更简单：右上角 → Download KubeConfig）
kubectl -n cattle-system get secret | grep kubeconfig

# 重置 admin 口令（改完要重启）
kubectl -n cattle-system exec deploy/rancher -- reset-password

# 看 Fleet 的 GitRepo 同步状态
kubectl -n fleet-default get gitrepo

# 强制同步一次
kubectl -n fleet-default annotate gitrepo <name> force-sync=$(date +%s) --overwrite
```

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 本体 | `kubectl -n cattle-system logs deploy/rancher --tail=100` |
| Fleet | `kubectl -n cattle-fleet-system logs deploy/fleet-controller --tail=100` |
| 审计 | UI → 右上角 → 审计日志（如开启） |
| 指标 | Prometheus 抓 `rancher_*`（如开） |

## 7. 容量与水位

| 项 | 当前 | 说明 |
| --- | --- | --- |
| 内存 | 约 1.1 GiB | 全站前五 |
| 纳管集群 | 1（local） | 单集群，用不上多集群能力 |
| Fleet GitRepo | 少量 | — |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 4 项 |
| 每周 | 清 Completed Job（§4） |
| 每月 | 备份 Rancher 的 SQLite/PG；核对 kubeconfig 分发记录 |
| 每季 | 升级（见 `04-升级/`）；评估是否仍需要 Rancher（单集群场景可选） |

## 9. 变更与回退

- 改配置：改 values/CM → `helm upgrade` 或 `rollout restart`
- 升级：见 `04-升级/Rancher-2.13.x升级.md`
- 回退：见 `05-回退/Rancher-回退.md`

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 页面 502 | `get pod -n cattle-system` | 本体重启中 |
| UI 能开但集群 NotReady | `kubectl get --raw='/readyz'` | 集群本身有问题，不是 Rancher |
| Fleet 不同步 | `get gitrepo -n fleet-default` | 仓库凭据失效 / 网络 |
| 创建资源被拒 | `get pod -n cattle-system -l app=rancher-webhook` | 准入 webhook 挂了 |
| 大量 Completed Pod | `get job -n fleet-default` | 清理 Job，正常现象 |