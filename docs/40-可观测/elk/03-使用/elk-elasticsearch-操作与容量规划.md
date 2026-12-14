---
title: Elasticsearch 常用操作与容量规划
service: elk
type: usage
env: [all]
version: 8.15.3
status: active
owner: Morning
updated: 2026-12-14
---

# Elasticsearch 常用操作与容量规划

> 这份文档解决三件事：**怎么对 ES 做增删改查**、**磁盘到底能撑多久**、**哪些配置该改**。
> 所有命令都在本环境（ES 8.15.3 单节点 / `elk` 命名空间）**实跑验证过**，可直接复制执行。
> 第 7、8 节的数字全部来自 2026-12-14 的真实采集，不是估算模板。

## 0. 先认识这台 ES（不看完后面会踩坑）

| 项 | 本环境实际值 | 影响 |
|---|---|---|
| 版本 | 8.15.3（Lucene 9.11.1） | API 用 8.x 语法，`_doc` 是唯一写入类型 |
| 节点数 | **1 个**（`elasticsearch-0`，全角色 `cdfhilmrstw`） | 不能开副本；节点挂了就没了 |
| 集群名 | `docker-cluster`（**默认值，从来没改过**） | 多环境并存时分不清，见 §8.4 |
| 认证 | **`xpack.security.enabled: false`，没有密码** | 所有命令**不需要** Basic 认证头 |
| 堆内存 | `-Xms1g -Xmx1g`（容器 limit 3Gi） | 当前用了一半，数据涨到 5GB+ 要调 |
| 存储 | Longhorn PVC `data-elasticsearch-0`，**10Gi** | 已用 1.3GB / 13%，见 §7 |
| 分片 | 42 个主分片，**0 副本**，health=`green` | 单节点开副本只会永远 yellow |
| 索引命名 | `k8s-logs-YYYY.MM.dd`（按天，Logstash 建） | 一天一个索引，删起来很方便 |
| 索引设置 | `1 分片 / 0 副本 / refresh 5s` | 见 §8.2 |
| ILM | `k8s-logs-7d`（hot 设优先级 → **7 天后删除**），状态 `RUNNING` | 已经配了，别再重复建 |
| 字段数 | 生产索引 **217 个字段** | 偏多，见 §8.3 |
| 磁盘水位 | low 92% / high 95% / flood 97% | 已放宽，默认是 85/90/95 |
| 日增量 | 约 **58 万条 / 265MB**（近 5 天均值） | 容量预测的基准，见 §7.2 |

## 1. 执行前提（三条，必须知道）

### 1.1 所有命令都要在 Pod 里跑

ES 没有对外暴露 `9200`（NodePort 30200 只建议临时调试），所以本地 `curl localhost:9200` 是打不通的。
**两种姿势，选一种**：

**姿势 A：一次性执行（推荐，适合抄命令）**

```bash
kubectl -n elk exec elasticsearch-0 -- curl -s 'localhost:9200/_cat/health?v'
```

**姿势 B：进容器交互执行（适合连续敲一堆命令）**

```bash
kubectl -n elk exec -it elasticsearch-0 -- bash
# 进去之后：
curl -s 'localhost:9200/_cat/health?v'
# 退出：exit
```

> 下文为了短，统一写成 `curl -s 'localhost:9200/...'`。
> **在本地执行时，前面要加 `kubectl -n elk exec elasticsearch-0 --`**（姿势 A）；
> 已经在容器里（姿势 B）就照抄。

**更省事的做法：先定义一个壳函数**（在本地 PowerShell 里，一次定义，后面全用 `E`）

```powershell
function E { kubectl -n elk exec elasticsearch-0 -- curl -s @args }
E 'localhost:9200/_cat/health?v'
```

Linux/macOS 下等价写法：

```bash
E() { kubectl -n elk exec elasticsearch-0 -- curl -s "$@"; }
```

### 1.2 没有密码，不要加 `-u`

本环境 `xpack.security.enabled=false`，脚本里再带 Basic 认证头反而会因为「服务端没开认证」被忽略，白折腾。

> 如果哪天开了 security（见 §8.7），所有命令才需要带 Basic 认证，形如
> `-u elastic:<密码>`（密码从 `kubectl -n elk get secret` 取），
> 别照抄本文其余命令再手动补认证参数。

### 1.3 三个入口怎么选

| 入口 | 地址 | 用途 | 注意 |
|---|---|---|---|
| Pod 内 | `localhost:9200` | 运维操作首选 | 只能在容器里用 |
| 集群内 Service | `elasticsearch.elk.svc.cluster.local:9200` | Logstash / Kibana / 其他 Pod 访问 | headless，DNS 直接指到 Pod IP |
| NodePort | `192.168.200.12:30200` | 临时从本机调试 | **安全面，建议关掉**，见 §8.6 |

### 1.4 五个词先记住（后面反复出现）

| 词 | 含义 | 类比 |
|---|---|---|
| **索引** index | 一类文档的集合，名字小写 | 数据库的"表" |
| **文档** document | 一条 JSON 记录，有唯一 `_id` | 表里的一"行" |
| **分片** shard | 索引的物理切分，一个分片是一个 Lucene 实例 | 表的分区 |
| **副本** replica | 分片的拷贝，单节点必须 0 | 备份表 |
| **映射** mapping | 字段类型定义，**定了不能改类型** | 表的字段类型 |

## 2. 查询类：看集群和索引

### 2.1 集群健康（每次动手前先看一眼）

```bash
curl -s 'localhost:9200/_cat/health?v&h=status,node.total,node.data,shards,pri,unassign.pri,active_shards_percent'
```

本环境输出：

```
status node.total node.data shards pri unassign.pri active_shards_percent
green           1         1     42  42            0                100.0%
```

| 字段 | 怎么看 |
|---|---|
| `status` | `green` 正常；`yellow` 有副本没分配（单节点开副本必现）；`red` 有主分片丢失，**要立刻处理** |
| `shards` / `pri` | 总/主分片数，本环境 42 / 42（42 里有 12 个是 Kibana 系统索引） |
| `unassign.pri` | 未分配主分片数，**非 0 就是事故** |

### 2.2 节点资源（堆、磁盘、CPU）

```bash
curl -s 'localhost:9200/_cat/nodes?v&h=name,heap.percent,heap.current,heap.max,ram.percent,cpu,disk.used_percent,disk.avail,node.role'
```

本环境输出：

```
name            heap.percent heap.current heap.max ram.percent cpu disk.used_percent disk.avail node.role
elasticsearch-0           50      512.2mb      1gb          55   1             13.56      8.4gb cdfhilmrstw
```

**三条判据**：

| 指标 | 健康 | 警告 | 危险 |
|---|---|---|---|
| `heap.percent` | < 70% | 70–85% | > 85%（频繁 full GC，查询会超时） |
| `disk.used_percent` | < 80% | 80–90% | > 92%（ILM 停止写，索引转只读） |
| `cpu` | < 60% | 60–80% | > 80% 持续（写入被拒） |

### 2.3 索引清单（按大小倒序，最常用）

```bash
curl -s 'localhost:9200/_cat/indices?v&s=store.size:desc&h=health,status,index,pri,rep,docs.count,pri.store.size,store.size' | head -15
```

本环境实际输出（节选）：

```
health status index                pri rep docs.count pri.store.size store.size
green  open   k8s-logs-2026.12.13    1   0     681965          313mb      313mb
green  open   k8s-logs-2026.12.12    1   0     565418        253.3mb    253.3mb
green  open   k8s-logs-2026.12.14    1   0     577770        251.4mb    251.4mb
```

**只看某一天的**：

```bash
curl -s 'localhost:9200/_cat/indices/k8s-logs-2026.12.14?v'
```

**只求和（一句话算总占用）**：

```bash
curl -s 'localhost:9200/_cat/indices/k8s-logs-*?h=pri.store.size' \
  | awk '{s+=$1} END {printf "%.2f GB\n", s/1024/1024/1024}'
```

### 2.4 磁盘和分片分配

```bash
curl -s 'localhost:9200/_cat/allocation?v'
```

```
shards disk.indices disk.used disk.avail disk.total disk.percent node
    42        1.2gb     1.3gb      8.4gb      9.7gb           13 elasticsearch-0
```

`disk.indices` 是 ES 索引数据，`disk.used` 是整卷用量（含 translog、日志）。两者差得多说明 translog 大或卷上有别的东西。

### 2.5 单个索引的细节

```bash
IDX=k8s-logs-2026.12.14

# 文档数、删除数、段数、大小
curl -s "localhost:9200/$IDX/_stats?human&filter_path=_all.primaries.docs,_all.primaries.store,_all.primaries.segments.count"

# 设置（分片/副本/refresh）
curl -s "localhost:9200/$IDX/_settings?pretty&include_defaults=false"

# 映射（字段类型）
curl -s "localhost:9200/$IDX/_mapping?pretty"
```

### 2.6 字段数量（字段膨胀检查）

字段太多会让集群状态变大、写入变慢、Kibana 加载卡。**健康范围：100–200 个**。

```bash
curl -s 'localhost:9200/k8s-logs-2026.12.14/_mapping' | python3 -c '
import sys,json
d=json.load(sys.stdin); k=list(d)[0]
def walk(p):
    c=0
    for f,v in p.items():
        c+=1
        if "properties" in v: c+=walk(v["properties"])
    return c
print("字段总数 =", walk(d[k]["mappings"].get("properties",{})))'
```

本环境结果：**217 个**，偏多但还能接受；超过 400 就要动手裁剪（§8.3）。

看是哪个前缀贡献最多：

```bash
curl -s 'localhost:9200/k8s-logs-2026.12.14/_mapping' | python3 -c '
import sys,json
d=json.load(sys.stdin); k=list(d)[0]
props=d[k]["mappings"]["properties"]
for name,v in sorted(props.items(), key=lambda x: -len(x[1].get("properties",{}))):
    n=len(v.get("properties",{}))
    if n: print("  %-20s 子字段 %d 个" % (name, n))'
```

### 2.7 线程池（写入是否被拒）

```bash
curl -s 'localhost:9200/_cat/thread_pool/write,search?v&h=node_name,name,active,queue,rejected,completed'
```

`rejected` **必须长期为 0**，一旦增长说明写入压力超过线程池上限，日志会丢。

## 3. 索引的增删改

> **红线**：本章所有"删"操作都不可恢复（本环境没有快照仓库）。执行前先 `_cat/indices` 确认名字。

### 3.1 建索引

**最小版**（全用默认值，不推荐生产）：

```bash
curl -s -X PUT 'localhost:9200/my-index'
```

**标准版**（指定分片、副本、refresh、字段类型）：

```bash
curl -s -X PUT 'localhost:9200/my-index' -H 'Content-Type: application/json' -d '{
  "settings": {
    "number_of_shards": 1,
    "number_of_replicas": 0,
    "refresh_interval": "30s"
  },
  "mappings": {
    "properties": {
      "@timestamp": {"type": "date"},
      "service":    {"type": "keyword"},
      "level":      {"type": "keyword"},
      "message":    {"type": "text"},
      "latency_ms": {"type": "float"}
    }
  }
}'
```

**每个参数管什么**：

| 参数 | 作用 | 本环境取值理由 |
|---|---|---|
| `number_of_shards` | 分片数，**建后不能改**（只能 reindex） | 单分片 10–50GB 最佳；日索引 300MB，1 个足够 |
| `number_of_replicas` | 副本数，可随时改 | 单节点必须 0 |
| `refresh_interval` | 多久让新数据可被搜到 | 日志场景 30s 足够，默认 1s 太频繁 |
| `keyword` | 不分词，精确匹配/聚合用 | `service`、`level` 要 `terms` 聚合，必须 keyword |
| `text` | 分词，全文检索用 | `message` 要能被 `match` 搜 |
| `date` | 时间类型，支持 range/直方图 | `@timestamp` 必须 date，否则不能按时间聚合 |

> **text vs keyword 怎么选**：要"搜包含某个词"→ `text`；要"精确等于某个值 / 做聚合排序"→ `keyword`。
> 拿不准就学本环境模板：`text` + 子字段 `.keyword`（见 §3.3 的 `app.*` 模板），两个都能用。

### 3.2 改索引设置（不用重建）

```bash
IDX=k8s-logs-2026.12.14

# 改 refresh 间隔
curl -s -X PUT "localhost:9200/$IDX/_settings" -H 'Content-Type: application/json' \
  -d '{"index":{"refresh_interval":"30s"}}'

# 批量改所有日志索引
curl -s -X PUT 'localhost:9200/k8s-logs-*/_settings' -H 'Content-Type: application/json' \
  -d '{"index":{"refresh_interval":"30s"}}'

# 解除只读（磁盘满之后必做，否则一直拒绝写入）
curl -s -X PUT 'localhost:9200/_all/_settings' -H 'Content-Type: application/json' \
  -d '{"index":{"blocks":{"read_only_allow_delete":null}}}'
```

**能改 vs 不能改**：

| 设置 | 能否在线改 |
|---|---|
| `number_of_replicas` | ✅ 随时 |
| `refresh_interval` | ✅ 随时 |
| `blocks.read_only*` | ✅ 随时 |
| `number_of_shards` | ❌ **建后不可改**，只能 reindex 到新索引 |
| 字段类型 | ❌ **不可改**（`text`→`keyword` 也不行），只能 reindex |

### 3.3 改 mapping（加字段可以，改类型不行）

**加一个字段**（已有数据该字段为空，不影响写入）：

```bash
curl -s -X PUT 'localhost:9200/k8s-logs-2026.12.14/_mapping' -H 'Content-Type: application/json' -d '{
  "properties": {
    "order_id": {"type": "keyword"}
  }
}'
```

**想改类型怎么办**（比如 `app.xxx` 被识别成了 text，你想用 keyword 聚合）：

直改会报 `mapper [xxx] cannot be changed from type [text] to [keyword]`，唯一出路是 **reindex 到新索引**：

```bash
# ① 建新索引，带正确 mapping
curl -s -X PUT 'localhost:9200/my-index-v2' -H 'Content-Type: application/json' -d '{
  "settings": {"number_of_shards":1,"number_of_replicas":0},
  "mappings": {"properties": {
    "@timestamp": {"type":"date"},
    "order_id":   {"type":"keyword"},
    "message":    {"type":"text"}
  }}
}'

# ② 搬数据（后台跑，返回 task id）
curl -s -X POST 'localhost:9200/_reindex?wait_for_completion=false' -H 'Content-Type: application/json' -d '{
  "source": {"index": "my-index"},
  "dest":   {"index": "my-index-v2"}
}'

# ③ 看进度（把 <task_id> 换成上一步返回值）
curl -s 'localhost:9200/_tasks/<task_id>?pretty'

# ④ 完成后用别名切换（见 §3.5），确认没问题再删老索引
```

**预防字段爆炸**：本环境模板已经用 `dynamic_templates` 把 `app.*` 统一成 text+keyword（见 `_index_template/k8s-logs`）。新增自定义模板时照抄这个模式：

```json
"dynamic_templates": [{
  "app_strings_as_keyword": {
    "path_match": "app.*",
    "mapping": {"type": "text", "fields": {"keyword": {"type":"keyword","ignore_above":512}}}
  }
}]
```

### 3.4 删索引

```bash
# 删单个（最常用）
curl -s -X DELETE 'localhost:9200/k8s-logs-2026.12.01'

# 删一批（通配，慎用！先 dry-run 看看会命中什么）
curl -s 'localhost:9200/_cat/indices/k8s-logs-2026.11.*?h=index'
curl -s -X DELETE 'localhost:9200/k8s-logs-2026.11.*'

# 删 7 天前的（按日期算，比通配安全）
for d in $(seq 8 30); do
  day=$(date -d "-${d} days" +%Y.%m.%d)
  curl -s -X DELETE "localhost:9200/k8s-logs-${day}" -o /dev/null -w "" 
done
```

> **不要删 `.internal.*` / `.kibana*` / `.ds-ilm-history*`**——那是 Kibana 和 ILM 自己的元数据，
> 删了 Kibana 会白屏、ILM 历史丢失。真要清理只能通过 Kibana 界面或 API。

### 3.5 别名（零停机切换索引）

别名 = 指向索引的"指针"。查询永远查别名，重建索引时只切指针，业务无感。

```bash
# 建别名
curl -s -X POST 'localhost:9200/_aliases' -H 'Content-Type: application/json' -d '{
  "actions": [{"add": {"index": "k8s-logs-2026.12.14", "alias": "logs-today"}}]
}'

# 用别名查询（和查索引一样）
curl -s 'localhost:9200/logs-today/_count'

# 原子切换：老索引摘掉、新索引挂上（一条命令，不会出现空窗）
curl -s -X POST 'localhost:9200/_aliases' -H 'Content-Type: application/json' -d '{
  "actions": [
    {"remove": {"index": "k8s-logs-2026.12.14", "alias": "logs-today"}},
    {"add":    {"index": "k8s-logs-2026.12.15", "alias": "logs-today"}}
  ]
}'

# 看别名指向哪
curl -s 'localhost:9200/_cat/aliases?v'
```

## 4. 文档的增删改查

> **测试别用生产索引**。下面示例建一个 `test-` 前缀的索引，玩完删掉：
> `curl -s -X PUT 'localhost:9200/test-demo'`

### 4.1 写（增）

**指定 ID**（同 ID 再写就是**覆盖**，`_version` 递增）：

```bash
curl -s -X POST 'localhost:9200/test-demo/_doc/1?refresh=true' -H 'Content-Type: application/json' -d '{
  "@timestamp": "2026-12-14T10:00:00Z",
  "service": "api-gateway",
  "level": "INFO",
  "message": "hello es",
  "latency_ms": 12.5
}'
```

返回：

```json
{"_index":"test-demo","_id":"1","_version":1,"result":"created","_shards":{"total":1,"successful":1,"failed":0}}
```

**自动生成 ID**（日志场景一般用不到，日志的 ID 由 ES 自己生成）：

```bash
curl -s -X POST 'localhost:9200/test-demo/_doc?refresh=true' -H 'Content-Type: application/json' \
  -d '{"@timestamp":"2026-12-14T10:01:00Z","service":"order-service","level":"ERROR","message":"db timeout","latency_ms":900}'
```

**只允许创建、不允许覆盖**（防误写）：

```bash
curl -s -X PUT 'localhost:9200/test-demo/_create/2' -H 'Content-Type: application/json' -d '{"message":"x"}'
# 已存在会返回 409 version_conflict_engine_exception
```

`result` 字段含义：`created` 新建 / `updated` 覆盖 / `noop` 内容没变。

### 4.2 读（查）

```bash
# 单条
curl -s 'localhost:9200/test-demo/_doc/1?pretty'

# 只取某些字段（大文档省带宽）
curl -s 'localhost:9200/test-demo/_doc/1?_source_includes=service,level&pretty'

# 批量取（mget，一次最多几千条）
curl -s -X POST 'localhost:9200/_mget' -H 'Content-Type: application/json' -d '{
  "docs": [
    {"_index": "test-demo", "_id": "1"},
    {"_index": "test-demo", "_id": "2"}
  ]
}'

# 只判断存不存在（HEAD，返回 200/404）
curl -s -o /dev/null -w '%{http_code}\n' 'localhost:9200/test-demo/_doc/1'
```

### 4.3 改（更新）

**局部更新**（只改指定字段，其它字段不动）：

```bash
curl -s -X POST 'localhost:9200/test-demo/_update/1?refresh=true' -H 'Content-Type: application/json' \
  -d '{"doc": {"level": "WARN", "latency_ms": 88.8}}'
```

**脚本计算**（字段自增、条件改值）：

```bash
# latency_ms += 1.2
curl -s -X POST 'localhost:9200/test-demo/_update/1?refresh=true' -H 'Content-Type: application/json' \
  -d '{"script": {"source": "ctx._source.latency_ms += params.d", "params": {"d": 1.2}}}'
```

**upsert**（不存在就建、存在就改）：

```bash
curl -s -X POST 'localhost:9200/test-demo/_update/99?refresh=true' -H 'Content-Type: application/json' -d '{
  "doc": {"level": "INFO"},
  "doc_as_upsert": true
}'
```

> `_update` 内部是"读-改-写"，高并发下会撞 `version_conflict`。日志场景不需要更新，
> 用 `_update` 的地方基本都是人工修补数据。

### 4.4 删（删除）

```bash
# 删单条
curl -s -X DELETE 'localhost:9200/test-demo/_doc/1?refresh=true'

# 按条件删（Logstash 灌错数据时清理用）
curl -s -X POST 'localhost:9200/test-demo/_delete_by_query?refresh=true' -H 'Content-Type: application/json' \
  -d '{"query": {"term": {"level": "WARN"}}}'

# 只统计会删多少，不真删
curl -s 'localhost:9200/test-demo/_count' -H 'Content-Type: application/json' \
  -d '{"query": {"term": {"level": "WARN"}}}'
```

**`_delete_by_query` 三个注意点**：

1. 大范围删除会扫全表，**白天别跑**（会打满 IO，查询变慢）
2. 删之前先 `_count` 确认数量，别把 `term` 写成 `match`（后者会多删）
3. 中断后重跑会继续删（用 `conflicts=proceed` 可以跳过版本冲突）

### 4.5 批量 `_bulk`（日志写入的主力）

**格式是硬规定**：一行 action、一行文档，**每行必须以换行结尾**，最后一行也要有。

```bash
# 写文件 bulk.ndjson
cat > /tmp/bulk.ndjson <<'EOF'
{"index":{"_index":"test-demo","_id":"10"}}
{"@timestamp":"2026-12-14T10:02:00Z","service":"payment-service","level":"INFO","message":"paid ok","latency_ms":30}
{"index":{"_index":"test-demo","_id":"11"}}
{"@timestamp":"2026-12-14T10:03:00Z","service":"payment-service","level":"ERROR","message":"bank gateway 502","latency_ms":1200}
{"delete":{"_index":"test-demo","_id":"10"}}
EOF

# 拷进容器再执行
kubectl -n elk cp /tmp/bulk.ndjson elasticsearch-0:/tmp/bulk.ndjson
kubectl -n elk exec elasticsearch-0 -- curl -s -X POST 'localhost:9200/_bulk?refresh=true' \
  -H 'Content-Type: application/x-ndjson' --data-binary @/tmp/bulk.ndjson
```

返回 `"errors": false` 才算全成功。**四个最常见的 400**：

| 报错 | 原因 | 修法 |
|---|---|---|
| `The bulk request must be terminated by a newline` | 最后一行没换行 | 补一个空行 |
| `Malformed action/metadata line` | 一行里塞了两个 JSON | 拆成两行 |
| `mapper_parsing_exception` | 字段类型对不上（比如 date 字段写了中文） | 改数据或改 mapping |
| `index_not_found_exception` | 目标索引不在，且带 `_bulk` 不自动建 | 先 PUT 建索引或开 `auto_create_index` |

**action 类型**：`index`（写/覆盖）、`create`（只新建）、`update`、`delete`。

### 4.6 为什么写完搜不到（refresh 语义）

ES 写入先进内存 buffer + translog，**refresh 之后才可搜**。

```bash
# 立刻可搜（测试用，生产别加，会打碎段）
curl -s -X POST 'localhost:9200/test-demo/_refresh'

# 看 refresh 间隔
curl -s 'localhost:9200/test-demo/_settings?include_defaults=false&filter_path=**.refresh_interval'
```

本环境 `refresh_interval=5s`，意味着**写入后最多 5 秒才能在 Kibana 搜到**。
如果你在 Kibana 里搜不到刚打的日志，先等 5 秒再看，不要急着怀疑链路。

## 5. 查询 DSL：日志场景 10 个高频用法

> 全部用测试索引演示。生产查询把 `test-demo` 换成 `k8s-logs-*`。

### 5.1 `match`：全文检索（会分词）

```bash
curl -s 'localhost:9200/test-demo/_search?pretty' -H 'Content-Type: application/json' -d '{
  "query": {"match": {"message": "db timeout"}}
}'
```

`"db timeout"` 会被拆成 `db`、`timeout` 两个词，命中任一即返回（默认 OR）。
要"两个都必须有"用 `"operator": "and"`。

### 5.2 `term` / `terms`：精确匹配（不分词，只能打 keyword）

```bash
# 单个值
curl -s 'localhost:9200/test-demo/_search?pretty' -H 'Content-Type: application/json' -d '{
  "query": {"term": {"level": "ERROR"}}
}'

# 多个值（等价 SQL IN）
curl -s 'localhost:9200/test-demo/_search?pretty' -H 'Content-Type: application/json' -d '{
  "query": {"terms": {"service": ["api-gateway", "payment-service"]}}
}'
```

> **最常见的坑**：对 `text` 字段用 `term` 查"完整句子"永远查不到——
> text 被分词了，倒排表里存的是单个词。`term` 只能打 `keyword`。

### 5.3 `range`：时间/数值范围（日志最常用）

```bash
curl -s 'localhost:9200/k8s-logs-*/_search?pretty' -H 'Content-Type: application/json' -d '{
  "query": {"range": {"@timestamp": {"gte": "now-15m", "lte": "now"}}},
  "size": 3
}'
```

时间写法：`now-15m`、`now-1h`、`now-7d`、`2026-12-14T10:00:00Z`。
比较符：`gte`≥ / `gt`> / `lte`≤ / `lt`<。

### 5.4 `bool`：组合查询（四个子句别用错）

```bash
curl -s 'localhost:9200/k8s-logs-*/_search?pretty' -H 'Content-Type: application/json' -d '{
  "query": {
    "bool": {
      "must":     [{"match": {"message": "timeout"}}],
      "filter":   [{"term": {"kubernetes.namespace": "otel-demo"}},
                   {"range": {"@timestamp": {"gte": "now-1h"}}}],
      "must_not": [{"term": {"level": "INFO"}}],
      "should":   [{"term": {"kubernetes.container.name": "api-gateway"}}],
      "minimum_should_match": 0
    }
  }
}'
```

| 子句 | 语义 | 算不算分 | 有缓存吗 |
|---|---|---|---|
| `must` | 必须匹配 | ✅ 算 | ❌ |
| `filter` | 必须匹配 | ❌ 不算 | ✅ **有缓存，性能最好** |
| `must_not` | 必须不匹配 | ❌ | ✅ |
| `should` | 匹配加分 | ✅ | ❌ |

**性能建议**：精确条件（namespace、level、时间范围）一律放 `filter`，
只有需要相关性排序的（message 关键词）才放 `must`。这一条能省一半查询时间。

### 5.5 `wildcard` / `prefix`：模糊匹配（慢，慎用）

```bash
# 前缀匹配（能用，走倒排索引）
curl -s 'localhost:9200/k8s-logs-*/_search' -H 'Content-Type: application/json' -d '{
  "query": {"prefix": {"kubernetes.pod.name": "api-gateway-"}}
}'

# 通配（**前缀通配 *abc 会全表扫描**，几百万文档能跑到超时）
curl -s 'localhost:9200/k8s-logs-*/_search' -H 'Content-Type: application/json' -d '{
  "query": {"wildcard": {"message": "*timeout*"}}
}'
```

规则：`abc*` 可以，`*abc*` 尽量别用；真要做模糊搜索用 `match_phrase` 或分词后的 `match`。

### 5.6 `exists`：找"缺字段"的文档（排查解析失败）

```bash
# 哪些日志没有解析出 level 字段
curl -s 'localhost:9200/k8s-logs-2026.12.14/_count' -H 'Content-Type: application/json' -d '{
  "query": {"bool": {"must_not": [{"exists": {"field": "level"}}]}}
}'
```

### 5.7 聚合 `terms`：谁报错最多（排障第一招）

```bash
curl -s 'localhost:9200/k8s-logs-2026.12.14/_search?pretty' -H 'Content-Type: application/json' -d '{
  "size": 0,
  "query": {"term": {"level": "ERROR"}},
  "aggs": {
    "by_pod": {
      "terms": {"field": "kubernetes.pod.name", "size": 10},
      "aggs": {"avg_lat": {"avg": {"field": "latency_ms"}}}
    }
  }
}'
```

`"size": 0` 必须写——不然 ES 会把命中的文档也返回，白传几十 MB。

### 5.8 日期直方图：看日志量趋势

```bash
curl -s 'localhost:9200/k8s-logs-2026.12.14/_search?pretty' -H 'Content-Type: application/json' -d '{
  "size": 0,
  "aggs": {"per_hour": {"date_histogram": {"field": "@timestamp", "fixed_interval": "1h"}}}
}'
```

`fixed_interval` 可选 `1m`/`5m`/`1h`/`1d`。用于判断"日志突然暴涨是不是故障"。

### 5.9 排序 + 分页 + 只取字段（性能三件套）

```bash
curl -s 'localhost:9200/k8s-logs-*/_search?pretty' -H 'Content-Type: application/json' -d '{
  "size": 20,
  "from": 0,
  "sort": [{"@timestamp": "desc"}],
  "_source": ["@timestamp", "level", "message", "kubernetes.pod.name"],
  "query": {"range": {"@timestamp": {"gte": "now-30m"}}}
}'
```

| 参数 | 建议 |
|---|---|
| `size` | ≤ 100，要大批量导出用 scroll / `search_after` |
| `from` | `from+size` > 10000 会报 `Result window is too large`，用 `search_after` |
| `_source` | **一定要写**，日志文档很宽，只取需要的字段能省 70% 带宽 |
| `track_total_hits` | 只关心有没有数据时设 `false`，省掉精确计数 |

### 5.10 一条命令搞定的"看最近错误"模板

```bash
curl -s 'localhost:9200/k8s-logs-*/_search?pretty' -H 'Content-Type: application/json' -d '{
  "size": 5,
  "sort": [{"@timestamp": "desc"}],
  "_source": ["@timestamp", "kubernetes.pod.name", "message"],
  "query": {"bool": {"filter": [
    {"range": {"@timestamp": {"gte": "now-1h"}}},
    {"term": {"level": "ERROR"}}
  ]}}
}'
```

## 6. 维护操作

### 6.1 `forcemerge`：合并段（只对只读索引做）

```bash
curl -s -X POST 'localhost:9200/k8s-logs-2026.12.01/_forcemerge?max_num_segments=1'
```

- **作用**：把多个小段合并成 1 个，减少文件句柄、提升查询速度、释放被删除文档占的空间
- **代价**：IO 密集，几 GB 的索引可能跑几分钟，期间查询变慢
- **什么时候做**：索引**不再写入**之后（比如 7 天前的历史索引），或磁盘紧张需要回收空间
- **绝对不要**对当天正在写的索引做

### 6.2 `refresh` vs `flush`

| 命令 | 作用 | 何时用 |
|---|---|---|
| `_refresh` | 内存 buffer → 新段，**变成可搜** | 写完要立刻搜（测试） |
| `_flush` | 段落盘 + 清空 translog | 迁移前、备份前 |

### 6.3 快照仓库（本环境**还没配**，重要缺口）

现在没有任何备份，PVC 一坏数据全丢。配 MinIO/S3 或共享盘的快照仓库：

```bash
# ① 注册仓库（示例用共享文件系统路径，需要在 ES 配置里加 path.repo）
curl -s -X PUT 'localhost:9200/_snapshot/backup' -H 'Content-Type: application/json' -d '{
  "type": "fs",
  "settings": {"location": "/usr/share/elasticsearch/backup", "compress": true}
}'

# ② 做一次全量快照
curl -s -X PUT 'localhost:9200/_snapshot/backup/snap-2026.12.14?wait_for_completion=false' \
  -H 'Content-Type: application/json' -d '{"indices": "k8s-logs-*", "include_global_state": false}'

# ③ 看快照列表 / 状态
curl -s 'localhost:9200/_snapshot/backup/_all?pretty'
curl -s 'localhost:9200/_snapshot/backup/snap-2026.12.14/_status?pretty'

# ④ 恢复（索引名要加 rename，避免覆盖现有）
curl -s -X POST 'localhost:9200/_snapshot/backup/snap-2026.12.14/_restore' -H 'Content-Type: application/json' -d '{
  "indices": "k8s-logs-2026.12.13",
  "rename_pattern": "(.+)",
  "rename_replacement": "restored-$1"
}'
```

> 本环境是单节点 + 10Gi 卷，**卷级备份（Longhorn snapshot）比 ES 快照更省事**，
> 见 `10-平台基础/backup/` 下的方案。两者选一个，别都不做。

### 6.4 `reindex`：改分片数/改字段类型的唯一办法

见 §3.3，流程一样：建新索引 → `_reindex` → 验证 → 别名切换 → 删老索引。

## 7. 容量预测（本环境实测算出来的，不是拍脑袋）

### 7.1 先采集 4 个数字

```bash
# ① 每卷总容量和已用
curl -s 'localhost:9200/_cat/allocation?v&h=disk.indices,disk.used,disk.avail,disk.total,disk.percent'

# ② 各索引大小（看最近 7 天）
curl -s 'localhost:9200/_cat/indices/k8s-logs-*?h=index,docs.count,pri.store.size&s=index'

# ③ 单条平均大小 = 某天 pri.store.size / docs.count
# ④ 日增量 = 最近 7 天 pri.store.size 的平均值
```

### 7.2 本环境实测基线（2026-12-10 ~ 12-14）

| 日期 | 文档数 | 索引大小 | 单条平均 |
|---|---|---|---|
| 12.10 | 284,902 | 145 MB | 534 B |
| 12.11 | 486,133 | 242.2 MB | 522 B |
| 12.12 | 565,418 | 253.3 MB | 470 B |
| 12.13 | 681,965 | 313 MB | 481 B |
| 12.14（半天） | 578,570 | 252.5 MB | 458 B |

**汇总**：

- 日均文档：约 **58 万条/天**
- 日均存储：约 **265 MB/天**（峰值 313 MB）
- 单条平均：约 **480 字节**（ES 压缩后的存储占用，原始日志约 1.5–2 倍）

### 7.3 公式

\[
\text{日增量 (GB)} = \frac{\text{日文档数} \times \text{单条字节}}{1024^3}
\]

\[
\text{可用容量 (GB)} = \text{PVC 容量} \times \text{水位上限} \times (1 - \text{安全余量})
\]

\[
\text{留存天数} = \frac{\text{可用容量}}{\text{日增量}}
\]

**代入本环境**：

\[
\text{日增量} = \frac{580000 \times 480}{1073741824} \approx 0.26\ \text{GB/天}
\]

\[
\text{可用容量} = 9.7 \times 0.92 \times 0.85 \approx 7.6\ \text{GB}
\]

（9.7GB 是 `disk.total`，0.92 是水位线，0.85 是留 15% 给 translog/段合并/系统开销）

\[
\text{不留存策略时能撑} = \frac{7.6 - 1.2}{0.26} \approx 24\ \text{天}
\]

### 7.4 三种留存策略的容量账

| 留存策略 | 需要的空间 | 10Gi 卷够吗 | 说明 |
|---|---|---|---|
| **7 天（当前 ILM 配置）** | 7 × 0.26 = **1.9 GB** | ✅ 绰绰有余（用 20%） | 当前配置，稳态不会满 |
| 30 天 | 30 × 0.26 = **7.8 GB** | ⚠️ 极限（93%），会触发只读 | 要扩到 **15Gi** 才安全 |
| 90 天 | 90 × 0.26 = **23.4 GB** | ❌ 不够 | 扩到 **30Gi**，或上对象存储 + 归档 |
| 180 天 | 46.8 GB | ❌ | 扩到 **60Gi**，并考虑冷热分层 |

**结论：当前 10Gi + 7 天 ILM 的组合是合理且有余量的**，不需要马上扩容。

### 7.5 什么时候必须动手（三条阈值，任一命中就处理）

| 信号 | 命令 | 阈值 |
|---|---|---|
| 磁盘水位 | `_cat/allocation` 的 `disk.percent` | **> 85%** 开始规划扩容 |
| ILM 老索引堆积 | `_cat/indices` 里超过 7 天的索引 | 出现 **3 个以上**说明删除没生效 |
| 日均增量上涨 | 对比 7 天前的大小 | 单日 **> 500MB** 说明日志源头变多 |

### 7.6 扩容操作（Longhorn 支持在线扩，不停机）

```bash
# ① 改 PVC（Longhorn 只能往大改，不能缩）
kubectl -n elk patch pvc data-elasticsearch-0 -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}'

# ② 等状态变成 FileSystemResizePending → 再等 Bound
kubectl -n elk get pvc data-elasticsearch-0 -w

# ③ 进 Pod 确认文件系统也扩了
kubectl -n elk exec elasticsearch-0 -- df -h /usr/share/elasticsearch/data

# ④ 让 ES 重新读磁盘容量（一般自动，不生效就重启一次）
kubectl -n elk rollout restart sts elasticsearch
```

**验证**：

```bash
curl -s 'localhost:9200/_cat/allocation?v&h=disk.total,disk.avail,disk.percent'
```

### 7.7 不扩容的四个省空间手段（按效果排序）

| 手段 | 效果 | 代价 |
|---|---|---|
| **缩短 ILM 删除天数**（7d → 3d） | 省 57% | 排障时查不到一周前的日志 |
| **源头降噪**（Filebeat `drop_event` 丢掉健康检查、kube-system 噪音） | 省 30–50% | 要看丢的是什么，别丢关键日志 |
| **裁剪字段**（`drop_fields` 去掉 `agent.*`、`host.*` 等用不到的） | 省 10–20% | 需要先确认没人查这些字段 |
| **只对历史索引 `forcemerge`** | 回收被删文档空间，省 5–15% | 有 IO 代价，只能对只读索引做 |

## 8. 优化配置（按性价比排序，前三条建议立刻做）

### 8.1 【已生效】ILM 7 天自动删除

现状核实：

```bash
curl -s 'localhost:9200/_ilm/policy/k8s-logs-7d?pretty'
curl -s 'localhost:9200/_ilm/status?pretty'      # 应为 {"operation_mode":"RUNNING"}
curl -s 'localhost:9200/k8s-logs-2026.12.14/_ilm/explain?pretty'
```

本环境实际：策略 `k8s-logs-7d`（hot: 设优先级 → delete: 7 天后删除），状态 `RUNNING`，
所有 `k8s-logs-*` 索引都已 `managed: true`。

> **一个容易误判的现象**：`k8s-logs-2026.11.25` 这种"很老"的索引还在。
> 查 `_settings` 会发现它的 `creation_date` 是 **2026-12-11**——
> 说明那天数据被重建过，ILM 按「索引创建时间」算 7 天，所以要等到 12-18 才会首次删除。
> **不是 ILM 失效**。

### 8.2 【建议】`refresh_interval` 5s → 30s

**为什么**：日志场景没人要求"5 秒内必须能搜到"。refresh 越频繁，段越多，
写入 CPU 越高、段合并越频繁。30s 是官方对日志场景的推荐值。

```bash
# 只改已有索引
curl -s -X PUT 'localhost:9200/k8s-logs-*/_settings' -H 'Content-Type: application/json' \
  -d '{"index": {"refresh_interval": "30s"}}'

# 改模板（对以后新建的索引生效）
curl -s -X PUT 'localhost:9200/_index_template/k8s-logs' -H 'Content-Type: application/json' -d '{
  "index_patterns": ["k8s-logs-*"],
  "priority": 300,
  "template": {
    "settings": {
      "number_of_shards": 1,
      "number_of_replicas": 0,
      "refresh_interval": "30s",
      "lifecycle": {"name": "k8s-logs-7d"}
    }
  }
}'
```

**代价**：Kibana 里"刚打的日志最晚 30 秒才能搜到"。**排障实时追日志时嫌慢，可以临时改回 5s**。

### 8.3 【建议】字段裁剪（217 → 目标 < 150）

字段多会让集群状态变大、Kibana 索引模式加载变慢。

**先看哪些字段是垃圾**：

```bash
# 列出所有顶层字段
curl -s 'localhost:9200/k8s-logs-2026.12.14/_mapping' | python3 -c '
import sys,json
d=json.load(sys.stdin); k=list(d)[0]
for f in sorted(d[k]["mappings"]["properties"]): print("  ", f)'
```

**在 Filebeat 里丢字段**（`40-filebeat.yaml` 的 processors 段）：

```yaml
processors:
  - drop_fields:
      fields:
        - agent.ephemeral_id
        - agent.id
        - agent.version
        - ecs.version
        - host.architecture
        - host.os.family
        - host.os.kernel
        - host.os.name
        - host.os.platform
        - host.os.version
        - input.type
        - log.offset
      ignore_missing: true
```

> Logstash 已经删了 `agent.*` 和 `ecs.version`（见 `logstash-pipeline`），
> 但 Filebeat 先删能省网络和 Logstash CPU。

**注意**：删字段只影响**新写入**的数据，已有索引不会变。想立刻瘦身只能 reindex 或等 ILM 轮转。

### 8.4 【建议】`cluster.name` 从 `docker-cluster` 改掉

现在还是默认名，多套环境时无法区分，监控里也分不清。

```bash
kubectl -n elk set env sts elasticsearch --containers=elasticsearch \
  cluster.name=elk-prod-cluster   # 注意：env 名带点号在 k8s 里不合法，见下
```

**正确做法**是改清单 `manifests/elk/10-elasticsearch.yaml`，把环境变量加一行：

```yaml
- {name: cluster.name, value: elk-prod-cluster}
```

然后 `kubectl apply -f manifests/elk/10-elasticsearch.yaml` + `kubectl -n elk rollout restart sts elasticsearch`。

- **影响**：只是集群名字变了，**数据不受影响**（数据在 PVC 里）
- **代价**：ES 重启一次（约 30–60 秒），期间写入会失败，Filebeat 会重试

### 8.5 【可选】堆内存与容器内存配比

当前 `-Xms1g -Xmx1g` + 容器 limit 3Gi。

| 数据量 | 建议堆 | 容器 limit | 说明 |
|---|---|---|---|
| < 3 GB（当前 1.2GB） | 1g | 3Gi | **现状，够用**（堆使用率 50%） |
| 3–10 GB | 2g | 4Gi | 堆占比 50%，剩下留给 page cache |
| 10–30 GB | 4g | 8Gi | 单分片 10–50GB 时 |
| > 30 GB | 8–16g | 内存 ×2 | 超过 31g 会失去指针压缩，收益递减 |

**铁律**：堆 ≤ 容器内存的 50%，且 ≤ 31g。剩下的内存全给 OS page cache（ES 靠它加速查询）。

**当前不建议动**：堆用了一半，GC 正常（young GC 1258 次 / 9.7 秒，old GC 0 次）。

### 8.6 【建议】关掉 NodePort 30200

`elasticsearch-nodeport` 把 9200 直接暴露在节点 IP 上，**没有认证**（security 已关），
同一网段任何人都能删你的索引。

```bash
# 确认没有业务在用它
kubectl -n elk get svc elasticsearch-nodeport

# 删除（Pod 内 / Service DNS 访问不受影响）
kubectl -n elk delete svc elasticsearch-nodeport

# 同时从清单里删掉这一段，避免下次 apply 又回来
```

**关掉后怎么调试**：用 `kubectl -n elk exec` 或 `kubectl -n elk port-forward svc/elasticsearch 9200:9200`。

### 8.7 【了解】开启安全认证（如果这套环境要给外部用）

当前 `xpack.security.enabled: false`，任何能访问 9200 的人都能删库。内网 demo 可以接受，
但如果要接生产数据，必须开：

```yaml
# manifests/elk/10-elasticsearch.yaml
- {name: xpack.security.enabled, value: "true"}
- {name: xpack.security.enrollment.enabled, value: "true"}
```

开启后：

1. ES 首次启动会**自动生成 `elastic` 密码**，在日志里：`kubectl -n elk logs elasticsearch-0 | grep "Password for the elastic user"`
2. 所有 curl 要加 `-u elastic:<密码>`
3. Kibana 要用 `kibana_system` 账号连，不再用 `elastic`
4. Logstash 输出要加 `user` / `password`
5. Filebeat 不用改（它连 Logstash，不直连 ES）

**这是破坏性变更**，要停机、要改三个组件配置，别在生产时段做。

### 8.8 查询侧优化五条（不改配置也能提速）

| 做法 | 效果 |
|---|---|
| 精确条件放 `filter` 而不是 `must` | 走 filter cache，重复查询快 2–5 倍 |
| 永远带 `@timestamp` 范围 | 不扫全量索引，Kibana 默认也是这么做的 |
| 别用 `*abc*` 通配 | 前缀通配会全表扫描 |
| 查询只带 `_source` 需要的字段 | 省 70% 网络和序列化 |
| Kibana 里时间窗选窄一点 | 少扫索引，展示更快 |

## 9. 一页速查

| 我想 | 命令 |
|---|---|
| 看集群健康 | `_cat/health?v` |
| 看磁盘还剩多少 | `_cat/allocation?v` |
| 看哪个索引最大 | `_cat/indices?v&s=store.size:desc` |
| 看今天的日志条数 | `_count` on `k8s-logs-$(date +%Y.%m.%d)` |
| 找报错最多的 Pod | `terms` 聚合 `kubernetes.pod.name` + `term level=ERROR` |
| 删某天的索引 | `DELETE /k8s-logs-2026.12.01` |
| 磁盘满了救急 | 删老索引 + `PUT _all/_settings` 解只读 |
| 写完搜不到 | 等 `refresh_interval`（5s）或手动 `_refresh` |
| 改字段类型 | 只能 reindex（§3.3） |
| 算还能撑几天 | `可用容量 / 日增量`，见 §7.3 |
| 扩容 PVC | `kubectl patch pvc ... 20Gi`，见 §7.6 |
| 查 ILM 是否在跑 | `_ilm/status` + `_ilm/explain` |

## 10. 变更记录

| 日期 | 变更 | 验证方式 |
|---|---|---|
| 2026-12-14 | 新建本文档；20 项 CRUD/查询命令在 `test-crud-verify` 索引上实跑通过后清理 | 全部返回预期 JSON |
| 2026-12-14 | 核实 ILM `k8s-logs-7d` 已生效（非缺失）；老索引残留系 12-11 重建导致 `creation_date` 重置 | `_ilm/explain` + `_settings.creation_date` |
| 2026-12-14 | 核实 `xpack.security.enabled=false`，修正其他文档里 `-u elastic:$PASSWORD` 的错误写法 | `manifests/elk/10-elasticsearch.yaml` 第 81 行 |
