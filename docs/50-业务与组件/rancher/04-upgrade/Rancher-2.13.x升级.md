---
title: Rancher 2.13.x 线内升级
service: rancher
type: upgrade
env: [dev, test, prod]
version: 2.13.3
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/rancher/
---

# Rancher 升级到 2.13.x

> 覆盖 **2.13 同一条线内的 patch 升级**（2.13.3 → 2.13.4 …），形态是 `helm upgrade` 一个 release。
> **Rancher 官方明确不支持降级**：`helm rollback` 只把 Deployment 镜像退回去，`cattle-*` CRD 与 CR 实例不会退，退完基本等于集群失控。所以本文的重心不在「怎么升」，而在「升之前把退路留好」。

## 1. 升级概览

| 项 | 当前（2026-12-13 实测） | 目标 |
|---|---|---|
| Helm release | `cattle-system/rancher`，chart `rancher-2.13.3` | `rancher-2.13.<patch>` |
| 应用镜像 | `rancher/rancher:v2.13.3` | `v2.13.<patch>`（chart 会自动带） |
| 附属组件 | `rancher-webhook:v0.9.3`（Deployment）、fleet、turtles、capi | chart 内自带，版本随 chart 走 |
| 入口 | `https://rancher.corp.local`（gateway 反代 → Service 443） | 不变 |
| 数据位置 | local 集群 CRD + `cattle-system` 内 Secret（`bootstrap-secret`、`cacerts`） | 不动 |
| 停机窗口 | — | **5~15 分钟**，UI 不可用；已纳管集群的 agent 不受影响 |

**为什么「已纳管集群不受影响」**：downstream 的 `cattle-cluster-agent` 只依赖 local 集群的 API server + Rancher 的 tunnel，Rancher UI/控制面重启期间 agent 会重连。但如果升级导致 CRD 结构变化且 agent 版本不匹配，会在 10 分钟后开始报 `Reconnecting`，那就是真问题。

## 2. 破坏性变更（必读）

1. **降级不存在，只有「恢复快照」这一条路。**
   Rancher 的升级会往 `management.cattle.io` / `provisioning.cattle.io` 的 CRD 里加字段、改 schema、跑 `post-upgrade` job 迁移数据。`helm rollback` 回退的只是 Deployment 的镜像 tag，CRD schema 仍是新的，旧镜像读到不认识的字段会直接 `panic` 或把资源标成 `ErrApplied`。所以 §3 的 etcd 快照是**唯一有效退路**。

2. **不要用 `--reuse-values`。**
   这是 Rancher 升级最常见的坑：`helm upgrade --reuse-values` 会沿用**旧 chart 的 values 快照**，新 chart 里新增的默认值（通常是新组件的开关，比如某个新 CRD controller 的 `enabled`）不会被注入，结果是组件半装、UI 报错。正确做法是 `helm get values` 导出 → 用 `-f` 显式传入。

3. **chart 版本与镜像版本强绑定。**
   `rancher-2.13.x` 这个 chart 里写死了 `rancher/rancher:v2.13.x`。不要试图「用 2.13.3 的 chart 配 v2.14 的镜像」——Rancher 的 `rancher` binary 会校验自身版本与 chart 注入的 `CATTLE_SERVER_VERSION`，不一致会拒绝启动并打 `Version mismatch`。

4. **webhook 版本必须跟着走。**
   `rancher-webhook` 负责校验 `cattle-*` 资源的 admission。chart 升级会一起更新它；如果升级后 webhook 起不来（`CrashLoopBackOff`），所有 CRD 写入都会被拒（`failed calling webhook`），这时整个 Rancher 处于「只读且不能改」状态，比宕机更难查。

5. **`bootstrapPassword` 只在首次安装时生效。**
   升级时不用传，传了也不会改现有 admin 密码。升级后登录失败通常是 OIDC/LDAP 配置问题，不是密码问题——本环境 Rancher 是本地 admin + `RANCHER_ADMIN_PASS`，见 `.env`。

## 3. 前置检查

```bash
# 0. 现状快照
helm -n cattle-system list
helm -n cattle-system get values rancher -o yaml > /backup/rancher-values-$(date +%F).yaml
wc -l /backup/rancher-values-$(date +%F).yaml     # 判据：> 20 行，不是空 {}
kubectl -n cattle-system get deploy,pod -o wide
kubectl -n cattle-system get deploy rancher -o jsonpath='{.spec.template.spec.containers[0].image}'; echo

# 1. 接口健康
curl -sk https://rancher.corp.local/ping        # 判据：pong
curl -sk https://rancher.corp.local/v3/settings/ui-offline | jq -r .value

# 2. 已纳管集群状态（升级后对照）
kubectl get clusters.management.cattle.io
kubectl get nodes.management.cattle.io | head

# 3. etcd 快照（唯一有效退路，必须做）
#    单节点 kubeadm 集群，etcd 是静态 Pod
ssh root@192.168.200.12 'ETCDCTL_API=3 etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /backup/etcd-pre-rancher-$(date +%F-%H%M).db && \
  ETCDCTL_API=3 etcdctl snapshot status /backup/etcd-pre-rancher-$(date +%F-%H%M).db -w table'
# 判据：status 里 hash 非 0、totalKey 数量与当前集群量级相符（本环境约 1~2 万）

# 4. 目标 chart 版本存在且可拉
helm repo update rancher-stable
helm search repo rancher-stable/rancher --versions | head -8
# 判据：能看到 2.13.<patch>
```

判据汇总：

| 检查 | 通过标准 |
|---|---|
| values 导出 | 文件非空，含 `hostname: rancher.corp.local` |
| 接口 | `/ping` 返回 `pong` |
| 纳管集群 | `clusters.management.cattle.io` 全部 `Active` |
| etcd 快照 | 文件 >50MB，`snapshot status` 输出 totalKey >0 |
| chart | `helm search` 能看到目标版本 |

**etcd 快照没做成，不要继续。** 这是本文唯一不可妥协的一步。

## 4. 升级步骤

### 4.1 记录当前 revision（回退时精确指定）

```bash
helm -n cattle-system history rancher
# 记下最新的 revision 号，写进 §7
```

### 4.2 执行 helm upgrade

```bash
helm -n cattle-system upgrade rancher rancher-stable/rancher \
  --version 2.13.<patch> \
  -f /backup/rancher-values-$(date +%F).yaml \
  --set hostname=rancher.corp.local \
  --timeout 15m \
  --wait
```

参数说明：

| 参数 | 为什么必须 |
|---|---|
| `--version` | 不写会拉到 `latest`，可能是 2.14/2.15 大版本跳变 |
| `-f <导出的 values>` | 替代 `--reuse-values`，让新 chart 的默认值生效 |
| `--set hostname=` | 防止导出 values 里 hostname 被历史值污染 |
| `--wait` | 等所有 Deployment/Job 就绪才返回，否则 `helm upgrade` 会「成功」但组件还在起 |
| `--timeout 15m` | 单节点拉镜像慢，15m 是实测合理值 |

预期输出：

```
Release "rancher" has been upgraded. Happy Helming!
NAME: rancher
LAST DEPLOYED: ...
NAMESPACE: cattle-system
STATUS: deployed
REVISION: <n+1>
```

### 4.3 盯 post-upgrade Job

Rancher chart 会起若干 Job（`rancher-post-upgrade`、`cattle-cluster-agent` 相关）。`--wait` 已覆盖大部分，但保险起见：

```bash
kubectl -n cattle-system get jobs -w
kubectl -n cattle-system logs job/rancher-post-upgrade --tail=80
```

预期：`job completed`。红旗：`Error from server (AlreadyExists)` 反复重试超过 5 分钟 → 见 §6。

### 4.4 观察 rancher 与 webhook 两个 Pod

```bash
kubectl -n cattle-system rollout status deploy/rancher --timeout=600s
kubectl -n cattle-system rollout status deploy/rancher-webhook --timeout=300s
kubectl -n cattle-system logs deploy/rancher --tail=100 | grep -Ei 'error|panic|version mismatch'
```

正常启动序列：`Starting rancher server` → `Listening on :443` → `Rancher startup complete`。
红旗：`Version mismatch`、`failed to sync`、`panic: runtime error`。

## 5. 升级后验证

| 检查项 | 命令 | 期望 | 实测 |
|---|---|---|---|
| 存活 | `curl -sk https://rancher.corp.local/ping` | `pong` | |
| 版本 | `curl -sk https://rancher.corp.local/v3/settings/server-version \| jq -r .default` | `v2.13.<patch>` | |
| release 状态 | `helm -n cattle-system list` | `deployed`，REVISION 递增 | |
| webhook | `kubectl -n cattle-system get deploy rancher-webhook` | `1/1`，`RESTARTS 0` | |
| 纳管集群 | `kubectl get clusters.management.cattle.io` | 全部 `Active`，`SUMMARY` 里 node 数不变 | |
| 登录 | 浏览器 `https://rancher.corp.local` | 能进，集群列表正常渲染 | |
| CRD 可写 | 建一个测试 Project 再删 | 成功，无 `failed calling webhook` | |
| 审计日志 | `kubectl -n cattle-system logs deploy/rancher \| grep -c ERROR` | 无新增持续错误 | |

## 6. 回退触发条件

出现以下任一情况，**不要尝试 `helm rollback`**（会把状态搞得更乱），直接走 etcd 恢复：

- `/ping` 返回非 `pong` 超过 10 分钟
- `rancher` Pod `CrashLoopBackOff`，日志含 `Version mismatch` / `panic`
- `rancher-webhook` 起不来，导致所有 CRD 写入报 `failed calling webhook`
- 纳管集群从 `Active` 变 `Unavailable`，且 `cattle-cluster-agent` 日志报 `tunnel disconnect`
- 升级后 UI 能开但所有资源列表 500

etcd 恢复（只能在维护窗口做，会回滚**整个集群**到快照时刻）：

```bash
# 1. 停 Rancher（避免恢复期间写 CRD）
kubectl -n cattle-system scale deploy/rancher --replicas=0

# 2. 恢复 etcd（单节点，先把静态 Pod 的 manifest 移走）
ssh root@192.168.200.12 '
  mv /etc/kubernetes/manifests/etcd.yaml /root/etcd.yaml.bak
  sleep 10
  ETCDCTL_API=3 etcdctl snapshot restore /backup/etcd-pre-rancher-<时间>.db \
    --data-dir=/var/lib/etcd-restore
  rm -rf /var/lib/etcd/member && cp -a /var/lib/etcd-restore/member /var/lib/etcd/
  mv /root/etcd.yaml.bak /etc/kubernetes/manifests/etcd.yaml
  sleep 20
'
kubectl get nodes      # 判据：节点回来
kubectl -n cattle-system scale deploy/rancher --replicas=1
```

**etcd 恢复的代价**：快照之后所有 API 写入（新建 Pod、ConfigMap、Secret、Rancher 内的一切变更）全部丢失。这是 Rancher 升级不可逆性的真实成本，也是为什么 §3 要在升级前一刻做快照。

完整清单见 [`../05-rollback/Rancher-回退.md`](../05-rollback/Rancher-回退.md)。

## 7. 实测记录

| 项 | 值 |
|---|---|
| 执行时间 | 未执行（2.13.x 线升级预案，基线 2026-12-13 采集） |
| 停机时长 | 预期 5~15 分钟（UI 不可用，纳管集群 agent 不断） |
| 升级前版本 / digest | chart `rancher-2.13.3`，镜像 `rancher/rancher:v2.13.3`，webhook `v0.9.3` |
| 升级后版本 / digest | 执行时回填 |
| 遗留问题 | 官方不支持降级；`--reuse-values` 是高频坑；etcd 快照是唯一退路且代价为「丢快照后全部写入」 |

**执行后必须回填本表。**
