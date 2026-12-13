---
title: ELK 回退
service: elk
type: rollback
env: [all]
version: 8.15.3
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/elk/
  - scripts/elk/
---

# ELK 回退

> 本环境 ELK：`elk` 命名空间，四件套同版本 **8.15.3**。
> Elasticsearch 是 StatefulSet（1 副本，PVC `data-elasticsearch-0`，10Gi `longhorn`），
> Kibana / Logstash 是 Deployment，Filebeat 是 DaemonSet（读宿主机 `/var/log` 与容器日志）。
>
> **日志平台的回退有一个天然优势：数据可以丢。** 所以最稳的回退不是"恢复历史"，而是
> "退回旧镜像 + 清掉不兼容索引"，把可用性放在数据完整性前面。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 数据影响 |
|---|---|---|---|
| Kibana / Logstash 版本不匹配、打不开页面 | 3.1 A：只回对应组件镜像 | 2 min | 无 |
| ES 升级后集群红 / 索引不可读 | 3.1 B + 3.2 B：回镜像 + 删不兼容索引 | 15 min | 丢该时段日志 |
| 索引模板 / ILM 改错导致写入失败 | 3.3：模板回退 + 重建索引 | 10 min | 同上 |
| Filebeat 采集重复/缺失 | 3.3：DaemonSet 配置回退 | 5 min | 无 |
| 有 snapshot 仓库且需要保数据 | 3.2 A：snapshot 恢复 | 30 min | 恢复到快照点 |

**先定优先级**：日志平台的 KPI 是"新日志能进、能查"。历史数据可协商丢弃。
不要为了保住旧索引把平台卡在红状态半小时。

## 2. 回退前快照

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /root/backup/elk-$TS

# 1) 集群与索引现状（这是判断"哪些索引是新版本写的"的依据）
curl -s 'http://elasticsearch.elk:9200/_cluster/health?pretty' > /root/backup/elk-$TS/health.json
curl -s 'http://elasticsearch.elk:9200/_cat/indices?v&s=index' > /root/backup/elk-$TS/indices.txt
curl -s 'http://elasticsearch.elk:9200/_cat/templates?v' > /root/backup/elk-$TS/templates.txt
curl -s 'http://elasticsearch.elk:9200/_ilm/policy?pretty' > /root/backup/elk-$TS/ilm.json

# 2) 三份配置原文
kubectl -n elk get cm -o yaml > /root/backup/elk-$TS/configmaps.yaml
kubectl -n elk get ds,deploy,sts -o yaml > /root/backup/elk-$TS/workloads.yaml

# 3) Kibana 的看板/检索（saved objects）
curl -s -u "$ELASTIC_USER:$ELASTIC_PASS" -X POST \
  'http://kibana.elk:5601/api/saved_objects/_export' \
  -H 'kbn-xsrf: true' -H 'Content-Type: application/json' \
  -d '{"type":["dashboard","visualization","index-pattern","search"],"includeReferencesDeep":true}' \
  -o /root/backup/elk-$TS/kibana-objects.ndjson
ls -lh /root/backup/elk-$TS/kibana-objects.ndjson

# 4) 镜像清单
kubectl -n elk get sts,deploy,ds \
  -o custom-columns='KIND:.kind,NAME:.metadata.name,IMG:.spec.template.spec.containers[0].image' --no-headers \
  > /root/backup/elk-$TS/images.txt
```

判据：`kibana-objects.ndjson` 非空（几百 KB 起），`indices.txt` 能看到全部业务索引。

## 3. 回退步骤

### 3.1 应用层回退

**A. 只回 Kibana / Logstash（最常见）**

```bash
kubectl -n elk set image deploy/kibana \
  kibana=192.168.200.12:30090/library/kibana:8.15.3
kubectl -n elk set image deploy/logstash \
  logstash=192.168.200.12:30090/library/logstash:8.15.3

kubectl -n elk rollout status deploy/kibana   --timeout=300s
kubectl -n elk rollout status deploy/logstash --timeout=300s
```

**B. 回 Elasticsearch（StatefulSet）**

```bash
kubectl -n elk rollout undo sts/elasticsearch
kubectl -n elk rollout status sts/elasticsearch --timeout=900s
```

或显式指回版本：

```bash
kubectl -n elk set image sts/elasticsearch \
  elasticsearch=192.168.200.12:30090/library/elasticsearch:8.15.3
```

> ES 单副本，重启期间写入会 503。Filebeat 有本地 spool 会重试，Logstash 的 persistent queue 也会缓冲，
> 只要中断不超过 10 分钟一般不丢日志（取决于 spool 大小）。

**C. 回 Filebeat（采集端）**

```bash
kubectl -n elk rollout undo ds/filebeat
kubectl -n elk rollout status ds/filebeat --timeout=300s
```

### 3.2 数据层回退

**A. 有 snapshot 仓库（配了 S3/MinIO 时）**

```bash
# 看有哪些快照
curl -s -u "$ELASTIC_USER:$ELASTIC_PASS" 'http://elasticsearch.elk:9200/_snapshot/_all?pretty'

# 恢复（索引名不能与现存冲突，先关或删）
curl -s -u "$ELASTIC_USER:$ELASTIC_PASS" -X POST \
  'http://elasticsearch.elk:9200/_snapshot/<repo>/<snap>/_restore?wait_for_completion=false' \
  -H 'Content-Type: application/json' \
  -d '{"indices":"logs-*","ignore_unavailable":true,"include_global_state":false}'
```

**B. 无 snapshot（本环境默认，走"丢数据保可用"）**

```bash
# 1) 找出新版本写入、旧版本读不了的索引
#    典型特征：升级后创建的、或 health 为 red/yellow 的
curl -s 'http://elasticsearch.elk:9200/_cat/indices?v&health=red,yellow'

# 2) 只读打开、禁止写入，避免继续写坏
curl -s -u "$ELASTIC_USER:$ELASTIC_PASS" -X PUT \
  'http://elasticsearch.elk:9200/logs-*/_settings' \
  -H 'Content-Type: application/json' \
  -d '{"index.blocks.write":true}'

# 3) 删除不兼容索引（先确认业务能接受丢这段）
curl -s -u "$ELASTIC_USER:$ELASTIC_PASS" -X DELETE 'http://elasticsearch.elk:9200/logs-<日期>-*'

# 4) 回到旧镜像后，按旧模板重建索引（ILM 首次写入会自动建）
```

判据：`_cluster/health` 从 red 转 yellow/green，`_cat/indices` 不再有 unassigned shard。

### 3.3 配置回退

```bash
cd /root/cicd && git log --oneline -5 -- manifests/elk/

git checkout <上个好提交> -- manifests/elk/
kubectl -n elk apply -f manifests/elk/

# 配置类组件需要重启才生效（Kibana 部分配置支持 SIGHUP，统一重启最稳）
kubectl -n elk rollout restart deploy/kibana
kubectl -n elk rollout restart deploy/logstash
kubectl -n elk rollout restart ds/filebeat
```

Kibana 对象回退：

```bash
curl -s -u "$ELASTIC_USER:$ELASTIC_PASS" -X POST \
  'http://kibana.elk:5601/api/saved_objects/_import?overwrite=true' \
  -H 'kbn-xsrf: true' \
  --form file=@/root/backup/elk-$TS/kibana-objects.ndjson
```

索引模板回退（ILM/模板改错的场景）：

```bash
# 用备份的模板定义重新 PUT，注意 index_patterns 与 priority 要和原来一致
curl -s -u "$ELASTIC_USER:$ELASTIC_PASS" -X PUT \
  'http://elasticsearch.elk:9200/_index_template/logs-corp' \
  -H 'Content-Type: application/json' --data @template-fixed.json
```

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| Pod 就绪 | `kubectl -n elk get pod,sts,pvc` | 4 类组件全 Running，PVC Bound |
| 集群健康 | `curl -s .../_cluster/health` | `status` 为 green 或 yellow（单副本允许 yellow） |
| 版本 | `curl -s .../` 与 `.../kibana/api/status` | 都是 8.15.3 |
| 索引可写 | 手动写入一条测试文档 | `result: created` |
| 日志入库 | Kibana Discover 选最近 15 分钟 | 有新增日志，字段 `kubernetes.namespace` 有值 |
| Filebeat | `kubectl -n elk logs ds/filebeat --tail=50` | 无 `connection refused` / `bulk rejected` |
| 看板 | 打开「ELK 总览」看板 | 图表有数据，不报 field 不存在 |

## 5. 不可逆点（必读）

1. **ES 不支持降级。** 新版本写过的索引，旧版本二进制打不开（`index version too new`）。所以 3.2 B 的"删索引"不是偷懒，是唯一可行路径。
2. **snapshot 必须在升级前建。** 没有 snapshot 就没有数据回退，本环境未配 snapshot 仓库，等于默认接受丢日志。
3. **Kibana saved objects 与版本相关。** 高版本导出的 ndjson 导入低版本可能报 `unknown field`，必要时手工重建看板。
4. **`vm.max_map_count` 等内核参数不在 K8s 里管。** 回退镜像不会重置宿主机 sysctl，别在这上面找原因。

## 6. 回退后必须做的事

- 在 `../02-install/ELK日志平台K8s部署与使用.md` 的版本表补「已回退」标注
- 在 `../06-runbook/ELK使用手册.md` 的排障树补一条「升级后索引不可读 → 删索引重建」的路径
- 记录本次删掉的索引范围（时间区间、数据量），同步给需要补日志的团队
- **补建 snapshot 仓库**（MinIO 已在 `monitoring` 命名空间跑着，可直接复用），否则下次升级仍无退路
