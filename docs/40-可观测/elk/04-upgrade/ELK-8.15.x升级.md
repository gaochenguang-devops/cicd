---
title: ELK 8.15.x 线内升级
service: elk
type: upgrade
env: [dev, test, prod]
version: 8.15.3
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/elk/
---

# ELK 升级到 8.15.x

> 覆盖 **8.15 同一条线内的 patch 升级**（8.15.3 → 8.15.4/8.15.5 …）。
> 跳到 9.x 是完全不同的动作（JDK21 基线、移除 mapping types、Kibana 强制 `encryptionKey`），**不要用本文**，见 §2 末段。
> 本文所有命令在 `192.168.200.12` 上以 `kubectl` 直连执行。

## 1. 升级概览

| 项 | 当前（2026-12-13 实测） | 目标 |
|---|---|---|
| Elasticsearch | `elasticsearch:8.15.3`，StatefulSet 1 副本，`data-elasticsearch-0` 10Gi（Longhorn） | `8.15.<patch>` |
| Kibana | `kibana:8.15.3`，Deployment 1 副本 | 必须与 ES 完全同版本 |
| Logstash | `logstash:8.15.3`，Deployment 1 副本 | 必须与 ES 完全同版本 |
| Filebeat | `filebeat:8.15.3`，DaemonSet（每节点 1 个） | 必须与 ES 完全同版本 |
| 入口 | `https://kibana.corp.local`（经 gateway） | 不变 |
| 停机窗口 | — | **ES 冷停 3~8 分钟**；Kibana/Logstash 各 30~60s |

**版本必须四件齐平。** 这不是建议：Kibana 启动时会比对 ES 主版本与次版本，次版本不一致直接拒绝启动并打印 `Kibana server version ... is incompatible with Elasticsearch`;Filebeat 会对不上索引模板版本，导致 `filebeat-8.15.x` 索引 mapping 冲突、字段被丢弃。

## 2. 破坏性变更（必读）

1. **单节点集群没有「滚动」这个概念。**
   ES 是 1 副本 StatefulSet，`rollingUpdate` 实际就是「停一个、起一个」，中间有真空期。官方 rolling upgrade 文档要求「先关分片分配 → 逐个节点升级」，那是多节点才有的动作。单节点直接冷停，别照抄。

2. **升级前必须彻底停写，否则升完只能重建索引。**
   停写顺序：`filebeat → logstash → elasticsearch`。反过来做，Logstash 的 `elasticsearch output` 会在 bulk 失败后写死信队列（`/usr/share/logstash/data/dead_letter_queue`），日志就永久缺了一段。如果只想「不丢日志」，正确做法是**先让 Logstash 把队列写完**（`_node/stats` 的 `queue.events_count` 归零），再停 ES。

3. **没有 snapshot 仓库 = 没有逻辑备份。**
   本环境未配置 `path.repo`，`_snapshot` API 不可用。所以 §3 的备份只能是**卷级**：Longhorn snapshot 或停 Pod 后 tar PVC。卷级备份能恢复「整个索引目录」，但不能只恢复某一天的索引。

4. **8.15 内部 patch 不改变数据格式**，因此镜像回退是安全的；一旦跑过 9.x 再想回 8.x，Lucene 索引版本已升级，**不可回退**，只能恢复卷快照。

5. **8.15 → 9.x 的额外门槛**（要跳的话单独排期）：
   - 内嵌 JDK 变 21，JVM 参数 `-XX:+UseG1GC` 之类要复核；
   - `_type` 彻底移除，任何仍用 7.x 风格 `_doc/` 路径的客户端要改；
   - Kibana 9 强制要求 `xpack.encryptedSavedObjects.encryptionKey`（32 位以上），本环境当前未配置，升级前必须先在 `kibana.yml` 里加；
   - 跨大版本官方要求先升到 8.19 再升 9，**不能 8.15 直跳**。

## 3. 前置检查

```bash
# 0. 现状快照
kubectl -n elk get sts,deploy,ds -o wide
kubectl -n elk get pvc
kubectl -n elk get sts elasticsearch -o jsonpath='{.spec.template.spec.containers[0].image}'; echo

# 1. 集群健康（判据：status 为 green 或 yellow，且 unassigned_shards 全部是副本）
curl -sk -u elastic:${ELASTIC_PASSWORD} https://elasticsearch.elk.svc:9200/_cluster/health?pretty
# 单节点正常形态：status=yellow，number_of_replicas 配置为 0 时才会 green

# 2. 索引占用（估算备份空间，卷 10Gi）
curl -sk -u elastic:${ELASTIC_PASSWORD} https://elasticsearch.elk.svc:9200/_cat/indices?v&s=store.size:desc | head -15
curl -sk -u elastic:${ELASTIC_PASSWORD} https://elasticsearch.elk.svc:9200/_cat/allocation?v

# 3. Logstash 队列必须为空（判据：events_count = 0）
kubectl -n elk exec deploy/logstash -- curl -s localhost:9600/_node/stats/pipeline | grep -A2 '"queue"'

# 4. 卷快照（Longhorn）
kubectl -n longhorn-system get volumes.longhorn.io | grep -i elk
#   有 snapshot 能力就直接打快照；没有就走 §3.5 的 tar 备份法

# 5. tar 备份法（停 Pod 后从宿主机打包，最稳）
kubectl -n elk scale sts elasticsearch --replicas=0
kubectl -n elk wait --for=delete pod/data-elasticsearch-0 --timeout=180s
ssh root@192.168.200.12 'tar czf /backup/elk-es-$(date +%F).tgz -C /var/lib/longhorn 2>/dev/null || echo "走 longhorn 卷路径"'
kubectl -n elk scale sts elasticsearch --replicas=1
```

**Longhorn 卷的实际落盘路径**是 `/var/lib/longhorn/replicas/pvc-<uuid>-<hash>`，不是直接可读的目录结构。所以更可靠的做法是用 Longhorn UI 给卷打 snapshot：

```
https://longhorn.corp.local → Volume → 找到 pvc-data-elasticsearch-0 → Snapshot → Create
```

判据：

| 检查 | 通过标准 |
|---|---|
| 健康 | `status` 不是 `red`；`unassigned_shards` 数量等于「索引数 × 副本数」 |
| 磁盘 | `_cat/allocation` 的 `disk.avail` > 3GB |
| 队列 | Logstash `events_count` = 0 |
| 备份 | Longhorn snapshot 列表里有一条带当天时间戳的记录 |

## 4. 升级步骤

### 4.1 停写（顺序不能变）

```bash
kubectl -n elk scale ds filebeat --replicas=0
kubectl -n elk scale deploy logstash --replicas=0
sleep 15   # 等 Logstash 把 in-flight bulk 发完
kubectl -n elk get pods    # 判据：只剩 elasticsearch + kibana
```

### 4.2 冷停 ES

```bash
kubectl -n elk scale sts elasticsearch --replicas=0
kubectl -n elk wait --for=delete pod/data-elasticsearch-0 --timeout=180s
```

预期：`data-elasticsearch-0` 消失，PVC `data-elasticsearch-0` 保留（`Bound` 状态）。

### 4.3 换镜像（只换 ES）

```bash
kubectl -n elk set image sts/elasticsearch elasticsearch=docker.elastic.co/elasticsearch/elasticsearch:8.15.<patch>
kubectl -n elk scale sts elasticsearch --replicas=1
kubectl -n elk rollout status sts/elasticsearch --timeout=600s
```

预期：`partitioned roll out complete: 1 new pods have been updated`。

**观察日志**（ES 启动慢，别急）：

```bash
kubectl -n elk logs -f data-elasticsearch-0 | grep -Ei 'started|master|error|fatal'
```

正常序列：`recovered [N] indices into cluster_state` → `started` → `[data_elasticsearch_0] started`。
红旗：`failed to obtain node locks`（说明旧进程没退干净）、`disk usage exceeded flood-stage`（水位，见 §5）。

### 4.4 换 Kibana（必须同版本）

```bash
kubectl -n elk set image deploy/kibana kibana=docker.elastic.co/kibana/kibana:8.15.<patch>
kubectl -n elk rollout status deploy/kibana --timeout=300s
```

Kibana 启动后会连 ES 做一次 version check，失败会打：

```
Kibana server version 8.15.x is incompatible with Elasticsearch 8.15.y
```

看到这行说明两个 tag 打岔了，改回来即可（Kibana 无状态，改 tag 就是回退）。

### 4.5 换 Logstash 与 Filebeat

```bash
kubectl -n elk set image deploy/logstash logstash=docker.elastic.co/logstash/logstash:8.15.<patch>
kubectl -n elk scale deploy logstash --replicas=1
kubectl -n elk rollout status deploy/logstash --timeout=300s

kubectl -n elk set image ds/filebeat filebeat=docker.elastic.co/beats/filebeat:8.15.<patch>
kubectl -n elk scale ds filebeat --replicas=1
kubectl -n elk rollout status ds/filebeat --timeout=300s
```

### 4.6 如果换了 Dalio（ES 镜像里带 JDK）

不需要额外操作，`ES_JAVA_OPTS` 在 ConfigMap 里，镜像自带 JDK。但如果目标版本升到 9.x，`-Xms/-Xmx` 的默认值会变，要复核 `manifests/elk/` 里的 `ES_JAVA_OPTS`。

## 5. 升级后验证

| 检查项 | 命令 | 期望 | 实测 |
|---|---|---|---|
| 集群状态 | `curl -sk -u elastic:${ELASTIC_PASSWORD} https://elasticsearch.elk.svc:9200/_cluster/health` | `yellow`（单节点）；`red` 立即回退 | |
| 版本 | 同上 `/` | `number` = `8.15.<patch>` | |
| 索引未丢 | `_cat/indices?v` | 索引数量与升级前一致，`docs.count` 不为 0 | |
| 磁盘水位 | `_cat/allocation?v` | `disk.percent` < 85%（>85% 会触发 `low watermark` 只读） | |
| Kibana 可用 | 浏览器 `https://kibana.corp.local` → Discover | 左侧 index pattern 有 `filebeat-*`，能查到最近 15 分钟数据 | |
| Logstash 管道 | `kubectl -n elk exec deploy/logstash -- curl -s localhost:9600/_node/stats/pipeline` | `events.out` 持续增长，`events.filtered` 无异常归零 | |
| Filebeat 上报 | `kubectl -n elk logs ds/filebeat --tail=50` | 无 `Failed to publish events` / `connection refused` | |
| 新日志闭环 | 在某个 Pod 里 `echo test > /dev/stdout` 触发一条 | Kibana 5s 内能查到该条 | |

`yellow` 是单节点的正常形态（副本无法分配），**不要为了变绿去把 `number_of_replicas` 改成 0**——那会让后续扩节点时丢冗余。

## 6. 回退触发条件

出现以下任一情况，**立即回退**：

- `_cluster/health` 为 `red` 且 5 分钟内不自愈
- 启动日志出现 `failed to obtain node locks` / `IndexFormatTooNewException` / `Lucene version mismatch`
- Kibana 持续 5 分钟 502，或日志出现 `incompatible with Elasticsearch`
- 索引数量比升级前少（数据丢失的第一信号）
- Logstash `_node/stats` 的 `events.out` 在 10 分钟内为 0（管道断了）

回退：

```bash
# 1. 三个组件全部退回 8.15.3
kubectl -n elk set image sts/elasticsearch elasticsearch=docker.elastic.co/elasticsearch/elasticsearch:8.15.3
kubectl -n elk set image deploy/kibana kibana=docker.elastic.co/kibana/kibana:8.15.3
kubectl -n elk set image deploy/logstash logstash=docker.elastic.co/logstash/logstash:8.15.3
kubectl -n elk set image ds/filebeat filebeat=docker.elastic.co/beats/filebeat:8.15.3

# 2. 等 ES 起来，再起其余
kubectl -n elk rollout status sts/elasticsearch --timeout=600s
kubectl -n elk rollout status deploy/kibana deploy/logstash --timeout=300s
kubectl -n elk rollout status ds/filebeat --timeout=300s
```

若镜像回退后 ES 报 `IndexFormatTooNewException`，说明目标版本已经写过新格式索引 → **只能 Longhorn 卷快照回滚**（停 STS → Longhorn UI 恢复 snapshot → 起 STS）。这一步会丢失快照之后的日志，属于可接受损失。

完整清单见 [`../05-rollback/ELK-回退.md`](../05-rollback/ELK-回退.md)。

## 7. 实测记录

| 项 | 值 |
|---|---|
| 执行时间 | 未执行（8.15.x 线升级预案，基线于 2026-12-13 采集） |
| 停机时长 | 预期 ES 3~8 分钟 + Kibana/Logstash 各 30~60s |
| 升级前版本 / digest | `elasticsearch:8.15.3`、`kibana:8.15.3`、`logstash:8.15.3`、`filebeat:8.15.3`（四件齐平） |
| 升级后版本 / digest | 执行时回填 |
| 遗留问题 | 无 snapshot 仓库，只能卷级备份；`_cat/allocation` 曾因 10Gi 卷接近水位触发只读，已在备份方案中标注 |

**执行后必须回填本表。**
