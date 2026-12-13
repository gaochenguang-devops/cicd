---
title: Prometheus 改造 Thanos 长期存储与全局查询
service: thanos
type: install
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-13
---

# Prometheus 改造 Thanos 长期存储与全局查询

> 落地时间：2026-12-01（单节点 K8s `pxe-boot-test-1`）
> 改造对象：`monitoring` 命名空间的 `prometheus` Deployment
> 结果：Prometheus 本地 7 天 + MinIO 对象存储长期归档 + `thanos-query` 统一查询 + `thanos-compactor` 压缩降采样，已全部 Running 并验证通过。

---

## 0. 先把结论说清楚

| 要的东西 | 落地形态 | 一句话判据 |
| --- | --- | --- |
| 长期存储 | `thanos-sidecar` 把 Prometheus 的 2h 块上传到 MinIO（S3 兼容） | 桶里有 11 个块 / 137MiB，`mc du th/thanos` 能看到 |
| 全局查询 | `thanos-query` 同时挂 sidecar（近实时）+ store-gw（历史），NodePort `30097` | `/api/v1/stores` 里 `sidecar` 与 `store` 都 `lastError=null` |
| 历史可读 | `thanos-store` 把桶里的块挂成 StoreAPI | 只挂 store-gw 的临时 querier 能查回 2026-11-30 15:00 的 `sum(up)=23` |
| 压缩合并 | `thanos-compactor` 在桶里做 2h→12h/24h 合并 + 降采样 | 日志 `compacted blocks` → 新块 `level=3`，2 个源块标记删除 |
| 不破坏现有告警 | Prometheus 保留 7 天本地 TSDB，规则照旧 | `/api/v1/rules` 当时是 **6 组 / 27 条**（2026-12-10 重建后为 12 组 69 条） |

**这次改造没有把 Prometheus 换成远程写**，而是"本地保留 + sidecar 上传"，理由是：`--web.enable-lifecycle`、规则、Alertmanager 链路全部不动，出问题回滚只需删掉 sidecar 容器，风险最小。

---

## 1. 改造前的现状（决定了怎么改）

| 事实 | 影响 |
| --- | --- |
| Prometheus 是 Deployment（`strategy: Recreate`），无 PVC，数据在 hostPath `/data/monitoring/prometheus` | sidecar 必须和 prometheus **同 Pod 挂同一个 volume**，否则读不到 tsdb 目录 |
| 参数只有 `--storage.tsdb.retention.time=7d`，块大小默认（retention 的 10% ≈ 16h） | 必须加 `min-block-duration=2h` + `max-block-duration=2h`，否则 Prometheus 自己压出来的大块 sidecar 不上传 |
| 存量 TSDB 里已经有 Prometheus 压实过的 6h 块（`compaction.level=2`） | sidecar 默认**只上传 level=1**，不加 `--shipper.upload-compacted` 历史数据永远上不去（本文第 8 节坑 4） |
| 宿主根盘 64G，改造前已用 53G（剩 12G，触发 K8s `disk-pressure` 污点） | 先清 podman 闲置镜像腾到 21G，否则 Pod 直接 Pending（坑 1） |
| MinIO 官方镜像 `docker.io/quay.io:minio/*` 全部不可匿名拉取（401/denied/410） | 用 `bitnamilegacy/minio` + `bitnamilegacy/minio-client`，见第 4 节 |

---

## 2. 目标架构与数据流

```
                 ┌──────────────────────── Pod: prometheus (2/2) ───────────────────────┐
 scrape 目标 ───▶ │  prometheus:9090  ──tsdb 2h 块──▶  /prometheus (hostPath 7d)          │
 (ksm/node-exp/   │        ▲                                    │                       │
  argocd/...)     │        │ StoreAPI                          │ 上传 2h 块            │
                  │  thanos-sidecar:10901/10902 ────────────────┼──────────┐            │
                  └─────────────────────────────────────────────┼──────────┼────────────┘
                                                                ▼          ▼
                                              ┌──────────── MinIO ────────────┐
                                              │ bucket: thanos (S3 API 9000)  │
                                              └──────┬───────────────┬────────┘
                                                     │ 读块          │ 压实/降采样/保留
                                       ┌─────────────▼───┐   ┌───────▼─────────────┐
                                       │ thanos-store    │   │ thanos-compactor    │
                                       │ (StoreAPI 10901)│   │ (单实例，独占 bucket)│
                                       └─────────────┬───┘   └─────────────────────┘
                                                     │
                                        ┌────────────▼─────────────┐
                                        │ thanos-query (统一 PromQL)│  NodePort 30097
                                        │ sidecar + store 两路合并  │
                                        └──────────────────────────┘
```

一句话：**sidecar 管"最近还在本地"的数据，store 管"已经进对象存储"的数据，query 把两路合成一条时间轴，compactor 在桶里做后台整理。**

---

## 3. 组件与端口分配（现场对照用）

| 组件 | 类型 / 副本 | 镜像 | 端口 | NodePort | 数据落点 |
| --- | --- | --- | --- | --- | --- |
| `prometheus` | Deployment 1（Recreate） | `harbor.corp.local/library/prometheus:v2.55.1` | 9090 | — | `/data/monitoring/prometheus`（7d） |
| `thanos-sidecar` | 同 Pod 第二容器 | `library/thanos:v0.36.1` | gRPC 10901 / HTTP 10902 | — | 只读 tsdb + 写 `thanos.shipper.json` |
| `minio` | Deployment 1（Recreate） | `library/minio:bitnami` | 9000 / 9001 | — | `/data/thanos/minio` |
| `minio-init` | Job 1 次 | `library/minio-client:bitnami` | — | — | 建桶 `thanos` |
| `thanos-store` | Deployment 1（Recreate） | `library/thanos:v0.36.1` | 10901 / 10902 | — | `/data/thanos/store`（索引缓存 2.8M） |
| `thanos-query` | Deployment 1 | `library/thanos:v0.36.1` | 10902 / 10901 | **30097** | 无状态 |
| `thanos-compactor` | Deployment 1（Recreate，**必须唯一**） | `library/thanos:v0.36.1` | 10902 | — | `/data/thanos/compactor` |

> 30095 已被 `podinfo` 占用，30093/30094 之前探测过空闲；本次取 **30097**（30096 被 webapp 占用）。

---

## 4. 前置：镜像、凭据、容量

### 4.1 镜像（已推到 Harbor，换环境照做一次即可）

```bash
# 701-thanos-push-images.sh 的等效命令（在能上外网的宿主机执行）
podman pull quay.io/thanos/thanos:v0.36.1
podman tag  quay.io/thanos/thanos:v0.36.1 harbor.corp.local/library/thanos:v0.36.1

podman pull docker.io/bitnamilegacy/minio:latest
podman tag  docker.io/bitnamilegacy/minio:latest harbor.corp.local/library/minio:bitnami

podman pull docker.io/bitnamilegacy/minio-client:latest
podman tag  docker.io/bitnamilegacy/minio-client:latest harbor.corp.local/library/minio-client:bitnami

podman login harbor.corp.local -u admin -p "$HARBOR_ADMIN_PASS"
for i in thanos:v0.36.1 minio:bitnami minio-client:bitnami; do
  podman push "harbor.corp.local/library/$i"
done
```

预期输出：三行 `Writing manifest to image destination` / `Storing signatures`。
判据：`curl -u admin:xxx https://harbor.corp.local/api/v2.0/projects/library/repositories` 里能看到这三个仓库。

**为什么不用官方 MinIO 镜像**（2026-12-01 实测，不要再试）：

| 源 | 结果 |
| --- | --- |
| `quay.io/minio/minio:*` / `mc:*` | `401 unauthorized` |
| `docker.io/minio/minio:*` / `mc:*` | `denied`（仓库受限） |
| `docker.io/bitnami/minio:latest` | `manifest unknown` |
| `dl.min.io` 二进制 | `410 Gone`（MinIO 已撤） |
| `ghcr.io/seaweedfs/seaweedfs:latest` | `manifest unknown` |
| **`docker.io/bitnamilegacy/minio:latest`（285MB）/ `minio-client:latest`（168MB）** | **可拉 ✅** |

### 4.2 凭据（写进本地 `.env`，用占位符渲染，不要硬编码到清单）

```bash
# .env（已追加，勿提交）
THANOS_S3_USER=thanos
THANOS_S3_PASS=<24 位随机串>
```

清单里统一写 `${THANOS_S3_USER}` / `${THANOS_S3_PASS}`，下发时 `envsubst` 注入：

```bash
export THANOS_S3_USER=thanos THANOS_S3_PASS=<口令>
envsubst < manifests/monitoring/33-thanos-objstore.yaml | kubectl apply -f -
```

### 4.3 容量（必须先处理，否则 Pod 调度不上去）

```bash
df -h / | tail -1
podman system df              # 看 reclaimable
podman image prune -a -f      # 只删未使用镜像；已推 Harbor 的随时能重拉
df -h / | tail -1
```

实测：`64G 已用 52G 剩 13G（81%）` → 清掉 10.4G 闲置镜像 → **`42G 已用，剩 22G（67%）`**。（2026-12-11 复查：根盘 64G 用 44G / 69%，容器层已迁到独立 100G 盘。）
判据：剩余 ≥ 15G；`kubectl get node -o jsonpath='{...DiskPressure}'` 为 `False`（磁盘压力污点消失后 Pending 的 Pod 才会被重新调度）。

---

## 5. 清单变更一览

| 文件 | 状态 | 关键内容 |
| --- | --- | --- |
| `manifests/monitoring/30-prometheus.yaml` | **改** | Prometheus 加 2h 块参数；新增 `thanos-sidecar` 容器；Service 增开 10901 |
| `manifests/monitoring/32-minio.yaml` | 新增 | MinIO Deployment/Service + `minio-init` 建桶 Job |
| `manifests/monitoring/33-thanos-objstore.yaml` | 新增 | `thanos-objstore` CM（S3 endpoint / AK / SK / bucket） |
| `manifests/monitoring/34-thanos-store.yaml` | 新增 | Store Gateway（`--index-cache-size=500MB`、`--sync-block-duration=5m`） |
| `manifests/monitoring/35-thanos-query.yaml` | 新增 | 统一查询，NodePort 30097，`--query.partial-response` |
| `manifests/monitoring/36-thanos-compactor.yaml` | 新增 | 压实 + 降采样 + 保留策略，`--consistency-delay=10m` |
| `scripts/monitoring/701-thanos-push-images.sh` | 新增 | 三镜像 tag + push（`__HARBOR_ADMIN_PASS__` 占位） |
| `scripts/monitoring/702-thanos-apply.sh` | 新增 | 一步到位：建目录/改属主 → 部署 → 冒烟 |

### 30-prometheus.yaml 的两处关键 diff

```yaml
# 1) Prometheus 参数（不加这两行，sidecar 会把"还会变的块"当脏数据拒收）
- --storage.tsdb.min-block-duration=2h
- --storage.tsdb.max-block-duration=2h

# 2) 同 Pod 第二容器
- name: thanos-sidecar
  image: harbor.corp.local/library/thanos:v0.36.1
  securityContext: {runAsUser: 65534, runAsGroup: 65534}   # 必须与 prometheus 数据目录属主一致
  args:
    - sidecar
    - --prometheus.url=http://127.0.0.1:9090
    - --tsdb.path=/prometheus
    - --objstore.config-file=/etc/thanos/objstore.yaml
    - --grpc-address=0.0.0.0:10901
    - --http-address=0.0.0.0:10902
    - --shipper.upload-compacted     # 仅首次迁移需要，见坑 4
```

---

## 6. 实施步骤（可整段复制）

### Step 0 —— 渲染凭据、上传清单

```bash
# 本地（Windows / 仓库根目录）
python scripts/secrets/render.py scripts/monitoring/702-thanos-apply.sh --out _th_apply.sh
python scripts/tools/ssh_exec.py \
  --put "manifests\monitoring\30-prometheus.yaml=>/tmp/thanos-manifests/30-prometheus.yaml" \
  --put "manifests\monitoring\32-minio.yaml=>/tmp/thanos-manifests/32-minio.yaml" \
  --put "manifests\monitoring\33-thanos-objstore.yaml=>/tmp/thanos-manifests/33-thanos-objstore.yaml" \
  --put "manifests\monitoring\34-thanos-store.yaml=>/tmp/thanos-manifests/34-thanos-store.yaml" \
  --put "manifests\monitoring\35-thanos-query.yaml=>/tmp/thanos-manifests/35-thanos-query.yaml" \
  --put "manifests\monitoring\36-thanos-compactor.yaml=>/tmp/thanos-manifests/36-thanos-compactor.yaml" \
  --put "_th_apply.sh=>/tmp/th_apply.sh"
```

### Step 1 —— 宿主机数据目录与属主（**最容易漏**）

```bash
mkdir -p /data/thanos/{minio,store,compactor}
chown -R 1001:1001 /data/thanos/minio         # bitnami minio 默认 UID 1001
chown -R 1001:1001 /data/thanos/store /data/thanos/compactor   # thanos 官方镜像也是 1001
ls -ld /data/thanos/*
```

预期：三个目录都是 `drwxr-xr-x 1001 1001`。
判据：**属主必须是 1001**。`hostPath type: DirectoryOrCreate` 由 kubelet 以 root 创建，不 chown 会 `mkdir xxx: permission denied` 直接 CrashLoop（坑 2）。

### Step 2 —— MinIO + 建桶

```bash
envsubst < /tmp/thanos-manifests/32-minio.yaml | kubectl apply -f -
kubectl -n monitoring rollout status deploy/minio --timeout=180s
kubectl -n monitoring wait --for=condition=complete job/minio-init --timeout=120s
kubectl -n monitoring logs job/minio-init --tail=10
```

预期：

```
deployment "minio" successfully rolled out
job.batch/minio-init condition met
Bucket created successfully `th/thanos`.
[2026-12-01 01:52:57 UTC]     0B thanos/
```

判据：出现 `Bucket created successfully`。**bitnami legacy 镜像的 `MINIO_DEFAULT_BUCKETS` 实测不生效**，所以桶靠 Job 里的 `mc mb --ignore-existing` 建（坑 3）。

### Step 3 —— objstore 配置 + 改造 Prometheus

```bash
envsubst < /tmp/thanos-manifests/33-thanos-objstore.yaml | kubectl apply -f -
envsubst < /tmp/thanos-manifests/30-prometheus.yaml | kubectl apply -f -
kubectl -n monitoring rollout status deploy/prometheus --timeout=300s
kubectl -n monitoring get pod -l app=prometheus
```

预期：`prometheus-xxxx  2/2 Running`（两个容器都要 Ready，不然就是 sidecar 起了 prometheus 没起）。
判据：`kubectl -n monitoring exec deploy/prometheus -c prometheus -- wget -qO- http://127.0.0.1:9090/api/v1/status/flags` 里能看到 `"storage.tsdb.max-block-duration":"2h"`。

### Step 4 —— store / query / compactor

```bash
envsubst < /tmp/thanos-manifests/34-thanos-store.yaml  | kubectl apply -f -
envsubst < /tmp/thanos-manifests/35-thanos-query.yaml  | kubectl apply -f -
envsubst < /tmp/thanos-manifests/36-thanos-compactor.yaml | kubectl apply -f -

kubectl -n monitoring rollout status deploy/thanos-store --timeout=240s
kubectl -n monitoring rollout status deploy/thanos-query --timeout=240s
kubectl -n monitoring rollout status deploy/thanos-compactor --timeout=240s
```

预期（最终形态）：

```
NAME                         READY   UP-TO-DATE   AVAILABLE
deployment.apps/minio                1/1     1            1
deployment.apps/prometheus           1/1     1            1
deployment.apps/thanos-compactor     1/1     1            1
deployment.apps/thanos-query         1/1     1            1
deployment.apps/thanos-store         1/1     1            1
```

### Step 5 —— 等 sidecar 首次上传

sidecar 每 30s 扫一次 tsdb 目录；首次会把存量的块逐个上传（`upload new block` 一行一个块）。7 天 / 135MB 数据在本机 MinIO 上大约 2~3 分钟传完。

```bash
kubectl -n monitoring logs deploy/prometheus -c thanos-sidecar --since=10m | grep 'upload new block' | wc -l
kubectl -n monitoring logs deploy/prometheus -c thanos-sidecar --since=10m | grep -E 'upload new block|fail|overlap' | tail -5
```

预期：

```
ts=... caller=shipper.go:372 level=info msg="upload new block" id=01M8K8GV6VERKSZ3MTZMX8GDRX
ts=... caller=shipper.go:372 level=info msg="upload new block" id=01M8MRJXT66M19R809T4YM8Y16
...
```

判据：桶里的块数与本地块数对齐，`mc du th/thanos` ≈ 本地 tsdb 大小。

---

## 7. 验收（5 项，全部有实测输出）

### 7.1 统一查询入口的 StoreAPI 邻居

```bash
curl -s http://127.0.0.1:30097/api/v1/stores | python3 -m json.tool
```

实测：

```json
{"data":{
  "sidecar":[{"name":"prometheus.monitoring.svc.cluster.local:10901","lastError":null,
              "minTime":1795752547709,"maxTime":9223372036854775807,"labelSets":[{"cluster":"corp-single-node"}]}],
  "store":  [{"name":"thanos-store.monitoring.svc.cluster.local:10901","lastError":null,
              "minTime":1795752547709,"maxTime":1796054400000,"labelSets":[{"cluster":"corp-single-node"}]}]
}}
```

判据：两路都 `lastError=null`；`sidecar.maxTime` 是 `MaxInt64`（代表"一直有新数据"），`store.maxTime` 是桶里最新块的上界。

### 7.2 近实时查询（走 sidecar）

```bash
curl -s "http://127.0.0.1:30097/api/v1/query?query=count(up)"
```

实测：`{"status":"success","data":{"result":[{"metric":{},"value":[1796091107.595,"23"]}]}}`

### 7.3 历史查询（走 store → MinIO）

```bash
curl -s "http://127.0.0.1:30097/api/v1/query?query=sum(up)&time=1795960800"   # 2026-11-29 06:00
```

实测：`"value":[1795960800,"21"]`（那个时间点只有 21 个 target up，与当时现场一致）。

### 7.4 **隔离验证**：只挂对象存储也能查

这是最硬的一条——排除"其实是 sidecar 本地块在返回"的可能，临时起一个**只挂 store-gw** 的 querier：

```bash
kubectl -n monitoring run thanos-query-objtest --image=harbor.corp.local/library/thanos:v0.36.1 \
  --restart=Never --port=10902 -- \
  query --http-address=0.0.0.0:10902 --grpc-address=0.0.0.0:10901 \
  --store=thanos-store.monitoring.svc.cluster.local:10901
kubectl -n monitoring port-forward deploy/thanos-query-objtest 8098:10902 &
curl -s "http://127.0.0.1:8098/api/v1/query?query=sum(up)&time=1796031600"     # 2026-11-30 15:00
curl -s "http://127.0.0.1:8098/api/v1/query_range?query=sum(up)&start=1795990000&end=1796034000&step=3600"
```

实测：

```
{"status":"success","data":{"resultType":"vector","result":[{"metric":{},"value":[1796031600,"23"]}]}}
series= 1 points= 13 [[1795990000,'21'],[1795993600,'21'],[1795997200,'21']]
```

判据：这条 querier 的 `--store` 里**没有 prometheus**，能返回数据就证明"对象存储 → store-gw → querier"整条链路真的通了。

### 7.5 compactor 真的合并了块

```bash
kubectl -n monitoring logs deploy/thanos-compactor --since=20m | grep -E 'compaction available|compacted blocks|uploaded block|marking compacted'
```

实测（时间戳 02:05:57）：

```
msg="compaction available and planned" plan="[01M8DXC9G65NHZ74M2M2QHDXMB (min:1795752547709,max:1795759200000) 01M8K8GV6VERKSZ3MTZMX8GDRX (min:1795759201646,max:1795780800000)]"
msg="compact blocks" count=2 mint=1795752547709 maxt=1795780800000 ulid=01M8QNM0V8T8KGG8K1ZM83RPW7 sources="[01M8DXC9... 01M8K8GV...]"
msg="uploaded block" result_block=01M8QNM0V8T8KGG8K1ZM83RPW7
msg="marking compacted block for deletion" old_block=01M8DXC9G65NHZ74M2M2QHDXMB
msg="marking compacted block for deletion" old_block=01M8K8GV6VERKSZ3MTZMX8GDRX
```

块元数据侧印证：新块 `01M8QNM0V8T8KGG8K1ZM83RPW7 minTime=1795752547709 maxTime=1795780800000 level=3`，源块两条被 `level=3` 覆盖。

判据：`compacted blocks` 有新 ULID，且新块 `compaction.level` 比源块大；旧块进入 `deletion-mark.json`（compactor GC 会在后续周期真删）。

### 7.6 顺手确认"没搞坏原来的东西"

```bash
kubectl -n monitoring exec deploy/prometheus -c prometheus -- \
  wget -qO- http://127.0.0.1:9090/api/v1/rules | python3 -c 'import sys,json;d=json.load(sys.stdin);print("groups=",len(d["data"]["groups"]),"rules=",sum(len(g["rules"]) for g in d["data"]["groups"]))'
```

实测：`groups= 6 rules= 27`；`https://prometheus.corp.local` 仍是 200，Alertmanager / Grafana / blackbox 未受影响。

### 7.7 磁盘最终账

```
/dev/mapper/rlm-root   64G   43G   21G  68% /
138M  /data/thanos/minio        # 桶数据（压缩后与本地 135M 相当）
2.8M  /data/thanos/store        # store 的 index 缓存
48K   /data/thanos/compactor
135M  /data/monitoring/prometheus
```

---

## 8. 报错对照表（这次真踩的 6 个坑）

| 现象（原样报错/状态） | 根因 | 修法 |
| --- | --- | --- |
| `pod/minio Pending`；事件 `0/1 nodes are available: 1 node(s) had untolerated taint {node.kubernetes.io/disk-pressure}` | 根盘 81%~85%，kubelet 打了磁盘压力污点 | `podman image prune -a -f` 腾到 22G；污点消失后 Pending 会自然重调度（也可 `kubectl describe node` 确认 `DiskPressure=False`） |
| `thanos-store` / `thanos-compactor` CrashLoop：`mkdir /var/thanos/store/meta-syncer: permission denied` | thanos 官方镜像默认 **UID 1001**（不是 nobody/65534）；hostPath 目录属主是 root 或 65534 | `chown -R 1001:1001 /data/thanos/{store,compactor}`；若清单没变只是属主变了，需 `kubectl delete pod` 重建才生效 |
| sidecar 日志刷 `check exists: stat s3 object: The specified bucket does not exist` | 桶没建（`MINIO_DEFAULT_BUCKETS` 在 bitnami legacy 不生效） | 用 `minio-init` Job 跑 `mc mb --ignore-existing th/thanos` |
| `The Service "thanos-query" is invalid: spec.ports[0].nodePort: Invalid value: 30095: provided port is already allocated` | 30095 被 `podinfo` 占用 | 换 30097（30096 被 webapp 占，30093/30094 空着） |
| `thanos: error: unknown long flag '--enable-query-partial-results'` | v0.36 的 flag 名是 `--query.partial-response` | 改名即可 |
| sidecar 只传了 4 个块就不再上传，`thanos_shipper_uploads_total` 卡住，日志无报错 | **shipper 默认只上传 `compaction.level=1` 的块**（源码 `if m.Compaction.Level > 1 && !uploadCompacted { continue }`），存量 TSDB 里的 6h 块 level=2 被静默跳过 | 加 `--shipper.upload-compacted` 传一次；桶建立后再去掉，避免与 compactor 产物互相覆盖 |
| `thanos.shipper.json: permission denied` / 每次重启都重传 | sidecar 属主与 `/prometheus` 目录属主不一致 | sidecar 加 `securityContext: runAsUser/runAsGroup: 65534`（prometheus 数据目录是 nobody） |
| 只挂 store 的 querier 返回空结果 | 当时桶里只上传了 4 个块，查询时间段没有任何块覆盖；`thanos_bucket_store_series_blocks_queried_sum=0` 就是"没匹配到块" | 先把块传全（见坑 4），再看 `series_blocks_queried_sum` 是否 >0；也可用 `mc ls th/thanos` 对照块的 minTime/maxTime |

---

## 9. 容量与保留策略（这块盘是硬约束）

三层保留，从上到下逐层变粗：

| 层 | 位置 | 保留 | 受谁控制 |
| --- | --- | --- | --- |
| Prometheus 本地 | `/data/monitoring/prometheus` | 7 天 | `--storage.tsdb.retention.time=7d` |
| 对象存储原始块 | MinIO `thanos/`（level 1~3，2h/12h/24h） | 30 天 | compactor `--retention.resolution-raw=30d` |
| 对象存储 5m 降采样 | 同上（`index` 里多一份 5m 分辨率） | 90 天 | `--retention.resolution-5m=90d` |
| 对象存储 1h 降采样 | 同上 | 永久 | `--retention.resolution-1h=0d` |

**容量估算**（按当前现场标定）：7 天 ≈ 135MB（压缩后桶内 137MB，因为 TSDB 本身已经是压缩块，上传不再二次压）。

- 30 天原始：`135MB * 30/7 ≈ 580MB`
- 90 天 + 降采样：约 `1.5GB` 量级
- 结论：剩 21G 够跑很久，但**同盘还跑着 Harbor(4.9G) / Jenkins(0.8G) / sonarqube(0.4G) / artifactory(0.35G)（mysql-ha 已拆除）**，务必设监控：

```bash
# 已有规则 corp-capacity 里的 NodeFilesystemUsage 会按 85%/95% 告警；另加一条对象存储侧的
# thanos_bucket_store_blocks_loaded 掉 0 / thanos_shipper_uploads_total 长时间不涨，说明上传链路断了
```

**清理/腾空间的正确顺序**：先降 compactor 保留（`--retention.resolution-raw=14d`）→ 再降 Prometheus 保留 → 最后才动桶（`mc rm --recursive --force th/thanos/<ulid>` 会破坏索引，**不建议手删**）。

---

## 10. 日常运维

### 10.1 查历史 / 看全局

```bash
# 浏览器（推荐）：https://thanos.corp.local/graph   Basic Auth monitoring / ${GATEWAY_BASIC_PASS}
# 应急直连：http://192.168.200.12:30097/graph      （NodePort，不走网关、无鉴权，别长期当主入口）
curl -s -k -u "monitoring:$GATEWAY_BASIC_PASS" \
  "https://thanos.corp.local/api/v1/query?query=node_memory_MemAvailable_bytes&time=1795960800"
```

Grafana 想切到"全局视图"，把数据源 URL 从 `http://prometheus:9090` 改成 `http://thanos-query:10902` 即可（PromQL 完全兼容，只是历史区间能拉到 30 天）。

### 10.1.1 域名接入（2026-12-01 已完成）

`thanos.corp.local` 走既有 nginx 网关（`gateway` ns，VIP `192.168.200.210:443`，内部 CA 通配符证书），与 prometheus/alertmanager 共用 `monitoring` Basic Auth：

```yaml
# manifests/gateway/20-nginx-config.yaml（alertmanager 段之后）
server {
    listen 443 ssl;
    server_name thanos.corp.local;
    ssl_certificate     /etc/nginx/tls/tls.crt;
    ssl_certificate_key /etc/nginx/tls/tls.key;
    auth_basic           "corp monitoring";
    auth_basic_user_file /etc/nginx/auth/htpasswd;
    set $backend 10.100.39.106:10902;      # svc thanos-query.monitoring:10902
    location = /healthz { access_log off; auth_basic off; return 200 "ok\n"; }
    location / { proxy_pass http://$backend; }
}
```

下发与生效（**必须重建 Pod**，原因见下）：

```bash
kubectl apply -f manifests/gateway/20-nginx-config.yaml      # 改 CM
kubectl apply -f manifests/gateway/40-coredns-corp-zone.yaml # 集群内 DNS 补 thanos.corp.local
kubectl -n gateway rollout restart deploy/gateway
kubectl -n gateway rollout status  deploy/gateway --timeout=180s

# 宿主机 / 办公网机器 hosts（本机已加）：192.168.200.210 thanos.corp.local
```

> **坑**：`gateway` 的 nginx.conf 是 **subPath 挂载**（`mountPath: /etc/nginx/nginx.conf` + `subPath: nginx.conf`），subPath 的 configmap 卷**不会随 CM 更新而刷新**，`nginx -s reload` 读的仍是旧文件（表现为一直 `421 unknown host`）。必须 `rollout restart` 换新 Pod。
> 另外办公网对 `*.corp.local` 没有通配 DNS，未加 hosts 时 `thanos.corp.local` 会解析到代理伪地址 `198.18.0.x`；所以每台客户端要单独加一条 hosts。

验收：

```bash
curl -k https://thanos.corp.local/healthz                       # ok（免鉴权）
curl -k -o /dev/null -w '%{http_code}\n' https://thanos.corp.local/-/ready   # 401（无鉴权被挡）
curl -k -u monitoring:$GATEWAY_BASIC_PASS https://thanos.corp.local/api/v1/stores  # sidecar + store
```

黑盒探测已把 `https://thanos.corp.local/` 加进 `blackbox-http`（`50-blackbox` 的 `valid_status_codes` 含 401，所以带鉴权的站点也能判 up），入口探测目标 13→14，`probe_success{instance="https://thanos.corp.local/"}=1`。
（顺带发现并已修：`grafana.corp.local` 当时网关里根本没有 server 段（返回 421）、`coredns-corp-hosts` 也没条目，黑盒长期 0；补 vhost + hosts 条目后恢复，现 14/14 up。）

### 10.2 加一台 Prometheus（多集群/多副本）

每台都挂 sidecar，`external_labels` 必须有区分度（如 `cluster: corp-cluster-b`），query 侧改成 endpoint 发现或加 `--store`：

```bash
thanos query --store=prometheus-a:10901 --store=prometheus-b:10901 --store=thanos-store:10901 \
             --query.replica-label=replica
```

### 10.3 换真实 S3

只改一个 CM，三个组件一起滚：

```bash
kubectl -n monitoring create cm thanos-objstore --from-literal=objstore.yaml="$(cat objstore-s3.yaml)" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n monitoring rollout restart deploy/prometheus deploy/thanos-store deploy/thanos-compactor
```

`objstore-s3.yaml` 里 `endpoint` 换成 S3 域名、`insecure: false`、AK/SK 换成 IAM 临时凭据（建议用 IRSA）。

### 10.4 升级 thanos

```bash
podman pull quay.io/thanos/thanos:v0.37.x && podman tag ... harbor.corp.local/library/thanos:v0.37.x && podman push ...
# 顺序：先 store/query（无写入），最后 compactor（有状态，务必停完再起，只允许 1 个实例）
kubectl -n monitoring set image deploy/thanos-store thanos-store=harbor.corp.local/library/thanos:v0.37.x
kubectl -n monitoring set image deploy/thanos-query thanos-query=harbor.corp.local/library/thanos:v0.37.x
kubectl -n monitoring set image deploy/thanos-compactor thanos-compactor=harbor.corp.local/library/thanos:v0.37.x
kubectl -n monitoring set image deploy/prometheus thanos-sidecar=harbor.corp.local/library/thanos:v0.37.x
```

### 10.5 备份

对象存储就是备份本体：`mc mirror th/thanos /backup/thanos`（或 `mc mirror --preserve` 到另一套 MinIO）。Prometheus 本地目录不需要单独备份。

---

## 11. 回滚（5 分钟回到改造前）

```bash
# 1) 删掉 thanos 三兄弟和 MinIO（数据目录留着，随时可再起）
kubectl -n monitoring delete deploy thanos-query thanos-store thanos-compactor minio --ignore-not-found
kubectl -n monitoring delete svc  thanos-query thanos-store thanos-compactor minio --ignore-not-found
kubectl -n monitoring delete job  minio-init --ignore-not-found
kubectl -n monitoring delete cm   thanos-objstore --ignore-not-found

# 2) Prometheus 回到单容器（去掉 sidecar 与 2h 参数）
git checkout -- manifests/monitoring/30-prometheus.yaml   # 或手工删 sidecar 段
kubectl apply -f manifests/monitoring/30-prometheus.yaml
kubectl -n monitoring rollout status deploy/prometheus --timeout=180s
```

注意两点：
- 去掉 `max-block-duration=2h` 后 Prometheus 会恢复自己压实大块，**已上传到桶的块不受影响**（compactor 那边可以继续留着跑保留策略）。
- 如果桶里有 compactor 新产出的 12h/24h 块，回滚后 sidecar 也不会再引用它们；桶数据留着无害，确认不要了再 `mc rm -r th/thanos`。

---

## 12. 后续可做（按收益排序）

1. ~~**对外域名**：`gateway` 里加 `thanos.corp.local`~~ —— **2026-12-01 已完成**，见 10.1.1，现访问 `https://thanos.corp.local/graph`（`monitoring` Basic Auth），NodePort 30097 保留为应急。
2. **Grafana 数据源切换**：改成 `thanos-query:10902` 后，看板一次能拉 30 天，且换 Prometheus 实例不用改看板。
3. **compactor 高可用**：目前单实例单副本；生产要"单活"保障，可用 `StatefulSet replicas=1` + `PodDisruptionBudget`，或用 Thanos 官方 `--compact.concurrency` 调优。
4. **告警侧**：把 `thanos_shipper_uploads_total`、`thanos_bucket_store_blocks_loaded`、`thanos_compact_group_compactions_failures_total` 加进 `corp-selfmon` 组（现在还没加）。
5. **对象存储换真 S3 / 分布式 MinIO**：单盘 MinIO 只是"够跑通"，没有纠删码，盘坏=数据丢。

---

## 附录：文件清单

```
manifests/monitoring/
  30-prometheus.yaml            # 改：2h 块参数 + thanos-sidecar + svc 10901
  32-minio.yaml                 # 新：MinIO + 建桶 Job
  33-thanos-objstore.yaml       # 新：对象存储 CM
  34-thanos-store.yaml          # 新：Store Gateway
  35-thanos-query.yaml          # 新：统一查询（NodePort 30097）
  36-thanos-compactor.yaml      # 新：压实/降采样/保留
scripts/monitoring/
  701-thanos-push-images.sh     # 新：三镜像入 Harbor
  702-thanos-apply.sh           # 新：一键落地（建目录→部署→冒烟）
  703-thanos-verify.sh          # 新：验收（stores / 近实时 / 历史 / compactor / 磁盘）
manifests/gateway/
  20-nginx-config.yaml          # 改：新增 thanos.corp.local server 段（Basic Auth）
  40-coredns-corp-zone.yaml     # 改：corp.hosts 补 thanos.corp.local
.env / .env.example             # 新：THANOS_S3_USER / THANOS_S3_PASS
```

相关文档：[可观测性](../../design/可观测性.md)（组件与抓取矩阵）、[告警接入](../../alertmanager/install/告警接入.md)（规则与通道）。
