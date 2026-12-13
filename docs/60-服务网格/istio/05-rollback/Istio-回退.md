---
title: Istio 回退
service: istio
type: rollback
env: [all]
version: 1.31.5
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/istio/
  - scripts/istio/
---

# Istio 回退

> 本环境 Istio：`istio-system` 命名空间，**用 `istioctl install` 安装**（不是 Helm release，`helm list` 里看不到 istiod）。
> 组件：`istiod`、`istio-ingressgateway`、`istio-egressgateway`，均为 `1.31.5`；Kiali 单独用 Helm（`kiali-server-2.36.0`）。
>
> Istio 的回退比大多数组件友好：**官方支持数据面与控制面相差一个小版本**，
> 所以可以只回控制面，不必把所有 sidecar 一起重启。前提是没有跨大版本（1.30 → 1.32）。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 影响 |
|---|---|---|---|
| 升级 istiod 后配置下发失败、proxy 全 `STALE` | 3.1 A：回控制面 | 10 min | 期间新配置不生效 |
| 网关 502 / 证书异常 | 3.1 B：回网关 | 5 min | 入口流量中断 30 秒 |
| 某条 VirtualService 改错导致路由错乱 | 3.3：CR 回退 | 2 min | 仅该路由 |
| sidecar 注入后业务起不来 | 3.3：关注入 + 重建 Pod | 5 min | 该 namespace 业务重启 |
| 跨大版本（1.30 ↔ 1.32） | 需逐版本回退，见第 5 节 | 1 h+ | 全网格 |

## 2. 回退前快照

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /root/backup/istio-$TS

# 1) 当前安装清单（等价于 istioctl 的 IOP 渲染结果，回退可据此重放）
istioctl manifest generate > /root/backup/istio-$TS/manifest-$TS.yaml
wc -l /root/backup/istio-$TS/manifest-$TS.yaml

# 2) 版本三元组（client / control plane / data plane）
istioctl version > /root/backup/istio-$TS/version.txt
cat /root/backup/istio-$TS/version.txt

# 3) 代理同步状态（回退后要对比）
istioctl proxy-status > /root/backup/istio-$TS/proxy-status.txt
grep -c SYNCED /root/backup/istio-$TS/proxy-status.txt

# 4) 全部 Istio CR（VS/DR/Gateway/PeerAuthentication 等）
for k in virtualservices destinationrules gateways serviceentries peerauthentications authorizationpolicies; do
  kubectl get $k -A -o yaml >> /root/backup/istio-$TS/crs.yaml
done

# 5) 分析报告（记录回退前的已知问题，避免误判）
istioctl analyze -A > /root/backup/istio-$TS/analyze-before.txt 2>&1 || true
```

判据：`version.txt` 里三段版本号一致；`proxy-status.txt` 中 `SYNCED` 数量等于 sidecar 数。

## 3. 回退步骤

### 3.1 应用层回退

**A. 回控制面（istiod）**

Istio 没有 `istioctl rollback`，降级要用**对应版本的 istioctl** 重新 install：

```bash
# 1) 取旧版本 istioctl（1.31.5）
cd /root
curl -sL https://github.com/istio/istio/releases/download/1.31.5/istioctl-1.31.5-linux-amd64.tar.gz \
  | tar xz
./istioctl version --remote=false     # 确认是 1.31.5

# 2) 用旧二进制重装控制面（会覆盖现有 istiod）
./istioctl install -y \
  --set profile=default \
  --set values.global.proxy.image=proxyv2 \
  --set meshConfig.accessLogFile=/dev/stdout

# 3) 确认
kubectl -n istio-system rollout status deploy/istiod --timeout=600s
./istioctl version
```

> `istioctl install` 是幂等的：同版本重装无副作用；降版本会替换 Deployment 镜像与 CRD 中的部分默认值。
> **不要用 1.32 的 istioctl 去装 1.31 的控制面**，版本校验会直接拒绝。

**B. 回网关**

```bash
# 网关也是 istioctl 管的，随 A 一起回；单独回用相同二进制
./istioctl install -y --set profile=default
kubectl -n istio-system rollout status deploy/istio-ingressgateway --timeout=300s
kubectl -n istio-system rollout status deploy/istio-egressgateway  --timeout=300s
```

**C. 回 Kiali（Helm）**

```bash
helm -n istio-system history kiali-server
helm -n istio-system rollback kiali-server 3      # 回到上一个 revision
kubectl -n istio-system rollout status deploy/kiali --timeout=300s
```

**D. 数据面（可选，通常不用）**

控制面降级后，sidecar 仍是新版 proxy。Istio 允许数据面比控制面新一个小版本，**不必重启**。
只有出现 proxy 与控制面协议不兼容（日志 `failed to retrieve schema`）时才需要：

```bash
kubectl rollout restart deploy -n dev-app
kubectl rollout restart deploy -n test-app
kubectl rollout restart deploy -n prod-app
```

### 3.2 数据层回退

Istio 控制面**没有持久化数据库**，配置全部来自 K8s 里的 CRD。因此：

- 不需要"数据回退"
- 但 CRD 本身不回退：`istioctl install` 只会新增/更新 CRD，不会删除字段
- 如果升级引入了新的 CRD 字段，降级后旧控制面会忽略它（不报错，但也不生效）

```bash
# 确认 CRD 版本与旧控制面匹配（一般不匹配也能跑）
kubectl get crd virtualservices.networking.istio.io -o jsonpath='{.spec.versions[*].name}'; echo
```

### 3.3 配置回退

**A. CR 回退（路由/策略）**

```bash
cd /root/cicd && git log --oneline -5 -- manifests/istio/
git checkout <上个好提交> -- manifests/istio/
kubectl apply -f manifests/istio/

# 或者只回某一条
kubectl apply -f /root/backup/istio-$TS/crs.yaml
```

应用后确认下发：

```bash
istioctl proxy-status | grep -v SYNCED
istioctl analyze -A
```

**B. 关闭 sidecar 注入（业务 Pod 起不来时的止血）**

```bash
kubectl label namespace prod-app istio-injection=disabled --overwrite
kubectl -n prod-app rollout restart deploy
```

> 这一步会让该 namespace 的 Pod **彻底失去 mTLS 与流量治理**，属于临时止血，恢复后必须把标签改回
> `istio-injection=enabled` 并重建 Pod。

**C. 修改网格级配置（meshConfig）**

```bash
kubectl -n istio-system get cm istio -o yaml > /root/backup/istio-$TS/istio-cm.yaml
kubectl apply -f <旧版 istio cm>.yaml
kubectl -n istio-system rollout restart deploy/istiod
```

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| 版本一致 | `istioctl version` | client / control plane / data plane 都在允许范围（差 ≤1 minor） |
| 控制面就绪 | `kubectl -n istio-system get deploy` | istiod、两个 gateway 全 1/1 |
| 代理同步 | `istioctl proxy-status` | 全部 `SYNCED`，无 `STALE` / `NOT SENT` |
| 配置无错 | `istioctl analyze -A` | 无 `Error`，Warning 数量与回退前相当 |
| mTLS 正常 | `istioctl authn tls-check <pod>.<ns>` | STRICT 策略下显示 OK |
| 入口可达 | `curl -k -H 'Host: argocd.corp.local' https://<网关IP>/` | 200/302，不是 502 |
| 路由生效 | 请求一条带 VS 的路径 | 按规则命中，不 404 |
| Kiali | 打开 `https://kiali.corp.local` | 能进，拓扑图有流量 |

## 5. 不可逆点（必读）

1. **跨大版本不能一步回退。** 1.32 → 1.30 必须 1.32→1.31→1.30 逐版本走，且每个中间版本都要跑 `istioctl analyze`。直接跳版本会留下不兼容的 CRD 字段与 Envoy 配置。
2. **数据面版本窗口只有一个 minor。** 控制面 1.31 + proxy 1.33 会拒绝通信；回退时如果 sidecar 已升到更高版本，必须重启业务 Pod。
3. **CRD 不回退。** 旧控制面读新 CRD 一般兼容，但如果新版给字段加了校验，旧版写入会被拒。遇到时只能前滚。
4. **`istioctl` 版本必须与服务端匹配。** 用错版本会报 `Istio is not installed` 或版本校验失败，看起来像"集群坏了"，实际只是 CLI 不对。

## 6. 回退后必须做的事

- 在 `../02-install/Istio服务网格.md` 的版本表补「已回退至 1.31.5」
- 在 `../06-runbook/Istio服务网格手册.md` 的排障树补「proxy STALE → 查控制面版本」
- 检查所有 namespace 的注入标签是否还是 `enabled`（3.3 B 止血后容易忘改回）
- 用 `istioctl analyze -A` 的输出与回退前 `analyze-before.txt` 对比，确认没有引入新问题
- 若本次因 canary 升级失败回退，把「以后升级必须用 `--revision` 做双控制面」写进升级文档
