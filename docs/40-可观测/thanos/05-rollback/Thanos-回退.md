---
title: Thanos 回退
service: thanos
type: rollback
env: [all]
version: v0.36.1
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/monitoring/
  - scripts/monitoring/
---

# Thanos 回退

> 本环境 Thanos：`monitoring` 命名空间，v0.36.1 五个角色。
> `prometheus` 是 Deployment（`Recreate`，hostPath `/data/monitoring/prometheus`，保留 3d，2h 块）
> + 同 Pod 的 `thanos-sidecar`；另有独立的 `thanos-query`、`thanos-store`、`thanos-compactor`，对象存储是 `minio`。
>
> Thanos 的回退比 Prometheus 本身容易：**对象存储只追加、不修改**，旧版本能读新版本上传的块
> （块格式由 Prometheus 决定，Thanos 只负责搬运）。真正的风险在 **compactor**。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 数据影响 |
|---|---|---|---|
| query 升级后查询报错 / 页面 500 | 3.1 A：回 query 镜像 | 2 min | 查询中断 1 分钟 |
| store 起不来、历史数据查不到 | 3.1 A：回 store 镜像 | 3 min | 无 |
| compactor 升级后对象存储异常 / 块损坏 | 3.1 A + 3.2：回镜像 + 清 compactor 本地状态 | 10 min | 可能丢 downsample 结果 |
| Prometheus 升级后启动失败 | 3.1 B：回 Prometheus + sidecar | 5 min | 最近 2h 内存数据丢 |
| 改了 `objstore` 配置导致上传失败 | 3.3：Secret/ConfigMap 回退 | 3 min | 无 |

## 2. 回退前快照

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /root/backup/thanos-$TS

# 1) 全组件镜像清单
kubectl -n monitoring get deploy \
  -o custom-columns='NAME:.metadata.name,IMG:.spec.template.spec.containers[*].image' --no-headers \
  | grep -E 'prometheus|thanos|minio' > /root/backup/thanos-$TS/images.txt
cat /root/backup/thanos-$TS/images.txt

# 2) 查询侧现状（哪些 store 在用、数据时间范围）
curl -s 'http://thanos-query.monitoring:10902/api/v1/stores' > /root/backup/thanos-$TS/stores.json
curl -s 'http://thanos-query.monitoring:10902/api/v1/status/flags' > /root/backup/thanos-$TS/flags.json

# 3) 对象存储现状
mc alias set local http://minio.monitoring:9000 "$MINIO_USER" "$MINIO_PASS"
mc ls -r local/thanos/ > /root/backup/thanos-$TS/objstore-list.txt
wc -l /root/backup/thanos-$TS/objstore-list.txt

# 4) Prometheus TSDB 目录
kubectl -n monitoring exec deploy/prometheus -c prometheus -- \
  ls -la /prometheus | head -20 > /root/backup/thanos-$TS/tsdb.txt

# 5) 配置
kubectl -n monitoring get cm,secret -o yaml > /root/backup/thanos-$TS/config.yaml
```

判据：`objstore-list.txt` 能看到 `thanos/01/` 之类的块目录；`images.txt` 五行齐全。

## 3. 回退步骤

### 3.1 应用层回退

**A. Thanos 三个独立组件**

```bash
kubectl -n monitoring rollout undo deploy/thanos-query
kubectl -n monitoring rollout undo deploy/thanos-store
kubectl -n monitoring rollout undo deploy/thanos-compactor

kubectl -n monitoring rollout status deploy/thanos-query     --timeout=180s
kubectl -n monitoring rollout status deploy/thanos-store     --timeout=300s
kubectl -n monitoring rollout status deploy/thanos-compactor --timeout=300s
```

或显式指回版本：

```bash
for d in thanos-query thanos-store thanos-compactor; do
  kubectl -n monitoring set image deploy/$d \
    thanos=harbor.corp.local/library/thanos:v0.36.1
done
```

**B. Prometheus + sidecar（同一 Pod，必须一起回）**

```bash
kubectl -n monitoring rollout undo deploy/prometheus
kubectl -n monitoring rollout status deploy/prometheus --timeout=300s
```

`Recreate` 策略，会有 1–2 分钟指标断点。断点期间 Thanos 仍可查历史（对象存储里的块），
只是"最近 2 小时"会缺——因为那部分还在 Prometheus 内存/WAL 里。

**C. MinIO（对象存储本体）**

```bash
kubectl -n monitoring rollout undo deploy/minio
kubectl -n monitoring rollout status deploy/minio --timeout=300s
```

MinIO 回退不影响已有对象，但要确认数据目录 `/data/thanos/minio` 没被新版本迁移格式。

### 3.2 数据层回退

**A. 对象存储（thanos 目录）**

原则：**不删、不回滚**。对象存储是只追加的，旧版本 Thanos 能读新块。
只有当 compactor 写坏了块（表现为 query 报 `out of order` / `checksum mismatch`）时：

```bash
# 1) 先停 compactor，避免继续写
kubectl -n monitoring scale deploy/thanos-compactor --replicas=0

# 2) 列出可疑块（thanos tools 自带校验）
kubectl -n monitoring exec deploy/thanos-store -- \
  thanos tools bucket verify --objstore.config-file=/etc/thanos/objstore.yaml --repair

# 3) 无法修复的块，用 mc 移到隔离目录（不要 rm，保留取证）
mc mv --recursive local/thanos/01/BADULID/ local/thanos-quarantine/01/BADULID/
```

**B. compactor 本地状态**

compactor 有本地缓存与 `downsample` 记录，升级后格式不兼容会启动失败：

```bash
kubectl -n monitoring scale deploy/thanos-compactor --replicas=0
rm -rf /data/thanos/compactor/*
kubectl -n monitoring scale deploy/thanos-compactor --replicas=1
```

代价：downsample 结果需要重新生成（几小时到一天，取决于数据量）。5m/1h 降采样查询会暂时缺失。

**C. Prometheus 本地 TSDB**

Prometheus **不支持降级**：新版本写的块，旧版本可能报 `unexpected series` / `out of order`。

```bash
kubectl -n monitoring scale deploy/prometheus --replicas=0

# 保留现场
mv /data/monitoring/prometheus /data/monitoring/prometheus.broken-$(date +%s)

kubectl -n monitoring scale deploy/prometheus --replicas=1
kubectl -n monitoring rollout status deploy/prometheus --timeout=300s
```

从空目录启动，最近 3 天本地数据丢失，但 **7 天以上的历史仍在对象存储里，Thanos 查得到**——
这正是引入 Thanos 的价值。

### 3.3 配置回退

```bash
cd /root/cicd && git log --oneline -5 -- manifests/monitoring/

git checkout <上个好提交> -- manifests/monitoring/
kubectl -n monitoring apply -f manifests/monitoring/

# prometheus 配置改了要 reload（不是重启）
kubectl -n monitoring exec deploy/prometheus -c prometheus -- \
  wget -qO- --post-data='' http://localhost:9090/-/reload
```

`objstore.yaml` 在 ConfigMap `thanos-objstore` 里，回退后 sidecar 需要重启才重读（sidecar 不监听文件变化）：

```bash
kubectl -n monitoring rollout restart deploy/prometheus
```

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| 组件就绪 | `kubectl -n monitoring get deploy \| grep thanos` | 3 个 1/1，compactor 只有 1 副本 |
| query 可用 | `curl -s 'http://thanos-query.monitoring:10902/-/healthy'` | 200 |
| store 已注册 | `curl -s .../api/v1/stores` | 至少 2 个（sidecar + store）healthy |
| 历史可查 | query UI 查 7 天前的指标 | 有数据点，非空 |
| 新数据入库 | 查最近 5 分钟 `up` | 有数据 |
| 上传正常 | `kubectl -n monitoring logs deploy/prometheus -c thanos-sidecar --tail=50` | 无 `upload failed` / `permission denied` |
| compactor 正常 | `kubectl -n monitoring logs deploy/thanos-compactor --tail=50` | 无 `halt` / `overlaps` 报错 |

## 5. 不可逆点（必读）

1. **Prometheus 不能降级。** TSDB 块格式单向，回退只能清空本地数据（历史靠 Thanos 兜底）。
2. **compactor 不能多实例。** 回退期间如果新旧两个 compactor 同时跑，会对同一块重复压缩、产生 `overlaps` 并可能损坏。任何 compactor 操作前先确认副本数为 0。
3. **对象存储的块一旦被 compactor 改写就回不去。** 降采样后的块覆盖原始块（5m/1h），没有原始副本。
4. **sidecar 版本必须与 store/query 大体一致。** 跨 minor 通常兼容，跨大版本（0.3x → 0.4x）的 gRPC API 可能不兼容，回退时四个组件一起回。

## 6. 回退后必须做的事

- 在 `../02-install/Prometheus改造Thanos长期存储.md` 补「回退记录」：时间、回退了哪几个组件
- 若清空了 Prometheus 本地数据，标注「本地 3 天数据已丢，历史以对象存储为准」
- 检查 Grafana 的 Thanos 数据源是否仍指向 `thanos-query:10902`（回退不影响，但常被误改）
- 把 compactor 单实例的约束再写一遍到该文档「已知坑」
