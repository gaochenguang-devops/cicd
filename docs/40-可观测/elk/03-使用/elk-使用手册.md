---
title: ELK 使用手册
service: elk
type: usage
env: [dev, test, prod]
version: 8.15.3
status: active
owner: Morning
updated: 2026-12-13
paths: manifests/elk/
---

# ELK 使用手册

> 两件事：**要什么日志就搜出来**、**日志断了怎么修**。每一层配置项都写了「它管什么」，看完就知道该改哪。

## 1. 开始之前

```bash
kubectl -n elk get pod
# 期望：elasticsearch-0 1/1、kibana-xxx 1/1、logstash-xxx 1/1、filebeat-xxxxx（每节点一个）

curl -sk https://kibana.corp.local/api/status | jq -r '.status.overall.level'   # available
curl -sk -u elastic:$ELASTIC_PASSWORD https://kibana.corp.local/api/status      # 200
```

**判据**：`overall.level = available`。

**集群健康**：

```bash
kubectl -n elk exec elasticsearch-0 -- curl -s -u elastic:$ELASTIC_PASSWORD \
  'localhost:9200/_cluster/health?pretty' | jq '{status, number_of_nodes, active_shards, unassigned_shards}'
```

| status | 含义 | 要不要管 |
|---|---|---|
| `green` | 全部正常 | 不用 |
| `yellow` | 副本未分配 | **单节点必然 yellow**，正常 |
| `red` | 主分片未分配，部分数据不可查 | 必须处理 |

## 2. 第一次上手：搜出 maven-demo 的错误日志（5 分钟）

### 第 1 步：确认索引在写

```bash
kubectl -n elk exec elasticsearch-0 -- curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_cat/indices?v&s=index' | tail -10
```

**看到什么**：

```
health status index                     docs.count store.size
yellow open   logs-app-2026.12.13           18234     42.1mb
```

**判据**：今天的索引 `docs.count` 在涨（隔 10 秒再看一次，数字变大说明在写）。

### 第 2 步：Kibana 里建索引模式（只做一次）

`https://kibana.corp.local` → 左栏 `Stack Management` → `Index Patterns` → `Create index pattern`：

| 字段 | 填什么 | 作用 |
|---|---|---|
| Name | `logs-*` | 匹配所有 `logs-` 开头的索引（含按天切的） |
| Timestamp field | `@timestamp` | 时间轴用哪个字段，**填错所有时间筛选都失效** |

**判据**：创建后 `Discover` 里能看到数据。

### 第 3 步：在 Discover 里搜

`Discover` → 顶部选 `logs-*` → 时间选 `Last 24 hours` → 搜索框输入：

```
kubernetes.namespace : "prod-app" and message : "ERROR"
```

**KQL 语法速查**：

| 想要 | 写法 |
|---|---|
| 精确字段 | `kubernetes.namespace : "prod-app"` |
| 包含关键词 | `message : "Timeout"` |
| 排除 | `not message : "healthcheck"` |
| 通配 | `message : "connect*refused"` |
| 数值比较 | `http.response.status_code >= 500` |
| 多条件 | `a and b`、`a or b`、`(a or b) and c` |
| 存在字段 | `error.stack_trace : *` |

**判据**：结果条数 > 0，左侧 `Available fields` 能看到 `kubernetes.pod.name`、`log.level` 等。

### 第 4 步：按 Pod 聚合看谁在报错

`Discover` → 左侧字段列表点 `kubernetes.pod.name` 旁的 `+`（加到表格）→ 顶部 `Aggregated by` 或去 `Visualize`：

`Visualize` → `Create` → `Lens` → 索引 `logs-*`：

| 配置 | 值 | 作用 |
|---|---|---|
| 横轴 | `@timestamp`（Date histogram，间隔 Auto） | 时间趋势 |
| 纵轴 | Count of records | 条数 |
| 拆分系列 | `kubernetes.pod.name`（Top 5） | 按 Pod 分线 |

**判据**：图上能看出哪个 Pod 的线最高。

## 3. 四层配置详解（每项管什么）

> 这一节是「改配置前先搞清作用」。完整可复制的配置在 [`06-排障/ELK使用手册.md`](../06-排障/ELK使用手册.md)。

### 3.1 Filebeat：决定「收什么、发给谁」

```yaml
filebeat.autodiscover:            # 自动发现新 Pod，不用手工登记
  providers:
    - type: kubernetes
      node: ${NODE_NAME}          # 只采本节点，避免重复
      hints.enabled: true         # 允许 Pod 用 annotation 定制采集
filebeat.inputs:
  - type: container
    paths:
      - /var/log/containers/*.log  # containerd 的软链目录
    processors:                    # 采到后当场加工
      - add_kubernetes_metadata:   # 加 namespace/pod/label 字段
          default_indexers.enabled: true
      - drop_event:                # 丢掉不想收的
          when:
            equals: {kubernetes.namespace: kube-system}
output.logstash:
  hosts: ["logstash.elk.svc:5044"]
```

| 配置 | 作用 | 改了会怎样 |
|---|---|---|
| `autodiscover` | 自动发现新 Pod 并套用模板 | 关了就要手工写每个服务的路径 |
| `node: ${NODE_NAME}` | 只采本节点 | 去掉会让每节点都采全集群 → 日志重复 N 倍 |
| `paths` | 采集路径 | 写错 = 一条都收不到 |
| `add_kubernetes_metadata` | 补 `namespace/pod/container` 字段 | 去掉后无法按服务过滤，等于废了 |
| `drop_event` | 排除噪声 | 不排除会把 `kube-system` 的心跳刷满索引 |
| `output.logstash` | 下游地址 | 改错 → Filebeat 日志刷 `connection refused` |

**改完怎么生效**：

```bash
kubectl -n elk get cm filebeat-config -o yaml > /tmp/fb.yaml   # 改
kubectl -n elk apply -f /tmp/fb.yaml
kubectl -n elk rollout restart ds/filebeat
kubectl -n elk logs ds/filebeat --tail=30 | grep -iE 'error|harvester'
```

### 3.2 Logstash：决定「日志怎么拆」

```ruby
input { beats { port => 5044 } }
filter {
  # ① 先尝试当 JSON 解析（多数应用日志是 JSON）
  json { source => "message" target => "app" skip_on_invalid_json => true }

  # ② 不是 JSON 的，用 grok 拆常见格式
  grok {
    match => { "message" => "%{TIMESTAMP_ISO8601:ts} %{LOGLEVEL:level} %{GREEDYDATA:msg}" }
    tag_on_failure => ["_grokparsefailure"]
  }

  # ③ 统一时间字段
  date { match => ["ts", "ISO8601"] target => "@timestamp" }

  # ④ 丢无用字段，控索引大小
  mutate { remove_field => ["agent", "ecs", "host.os", "input"] }
}
output {
  elasticsearch {
    hosts => ["http://elasticsearch.elk.svc:9200"]
    user => "elastic"
    password => "${ELASTIC_PASSWORD}"
    index => "logs-app-%{+YYYY.MM.dd}"     # 按天切
  }
}
```

| 配置 | 作用 | 坑 |
|---|---|---|
| `json` | 把 JSON 日志拆成字段 | `skip_on_invalid_json: true` 必须有，否则非 JSON 日志整条丢 |
| `grok` | 正则拆纯文本 | 写错会打 `_grokparsefailure` 标签，日志还在但字段没了 |
| `date` | 用日志里的时间覆盖 `@timestamp` | 不配就用「收取时间」，补数据时会全错 |
| `mutate/remove_field` | 删大字段 | 不删 `agent`/`ecs` 会让索引膨胀 30%+ |
| `index` 名 | 决定索引怎么切 | 不加日期 → 单索引无限涨，迟早满 |

**判断 grok 是否失败**：

```bash
kubectl -n elk exec elasticsearch-0 -- curl -s -u elastic:$ELASTIC_PASSWORD \
  'localhost:9200/logs-app-*/_count' -H 'Content-Type: application/json' \
  -d '{"query":{"term":{"tags":"_grokparsefailure"}}}' | jq .count
```

**判据**：`0`。大于 0 说明有日志没解析成功（但它们仍然被存了，只是字段不全）。

### 3.3 Elasticsearch：决定「存多久、多大」

```yaml
# elasticsearch.yml 关键项
cluster.name: elk-cluster
node.name: elasticsearch-0
discovery.type: single-node          # 单节点必须写这个
xpack.security.enabled: true         # 开认证
bootstrap.memory_lock: true          # 锁内存，防 swap 抖动
```

| 配置 | 作用 | 建议 |
|---|---|---|
| `discovery.type: single-node` | 单节点模式 | 不写会一直等其它节点，起不来 |
| `xpack.security.enabled` | 认证 | 生产必须 true |
| `bootstrap.memory_lock` | 锁住堆内存 | 不锁会被 swap，查询变慢或超时 |
| JVM 堆 `-Xms/-Xmx` | 堆大小 | 设为容器内存的 50%，且 ≤ 31G |
| `ES_JAVA_OPTS` | 同上 | 本环境 `-Xms1g -Xmx1g` |

**ILM 策略（本环境已配好，先核实再动手）**：

> ⚠️ 本环境 `xpack.security.enabled=false`（见 `manifests/elk/10-elasticsearch.yaml` 第 81 行），
> **所有命令都不需要 Basic 认证参数**。加了反而说明你不清楚这套环境的状态。
>
> 另外注意：本文部分历史命令沿用了 `-u elastic:$ELASTIC_PASSWORD` 的写法，
> 在本环境（security 已关）**多余但无害**，直接去掉即可。

```bash
# ① 先确认现状：策略在不在、ILM 服务是否在跑
kubectl -n elk exec elasticsearch-0 -- curl -s 'localhost:9200/_ilm/policy/k8s-logs-7d?pretty'
kubectl -n elk exec elasticsearch-0 -- curl -s 'localhost:9200/_ilm/status?pretty'
#    期望：{"operation_mode":"RUNNING"}

# ② 看某个索引挂在哪个阶段
kubectl -n elk exec elasticsearch-0 -- curl -s 'localhost:9200/k8s-logs-2026.12.14/_ilm/explain?pretty'
```

本环境实际策略 `k8s-logs-7d` 是 **hot 设优先级 + delete 7 天删除**，索引按天由 Logstash 创建
（`index => "k8s-logs-%{+YYYY.MM.dd}"`），**没有用 rollover**——按天切索引已经达到了同样效果。

要新建一个策略时（换个名字，别覆盖在用的）：

```bash
# 建策略：hot 只设优先级、7 天后删除
kubectl -n elk exec elasticsearch-0 -- curl -s -X PUT \
  'localhost:9200/_ilm/policy/logs-7d' -H 'Content-Type: application/json' -d '{
  "policy": {"phases": {
    "hot":    {"actions": {"set_priority": {"priority": 100}}},
    "delete": {"min_age": "7d", "actions": {"delete": {}}}
  }}}'

# 挂到模板（只影响模板创建出来的新索引，已有索引要单独 PUT _settings）
kubectl -n elk exec elasticsearch-0 -- curl -s -X PUT \
  'localhost:9200/_index_template/logs-template' -H 'Content-Type: application/json' -d '{
  "index_patterns": ["logs-*"],
  "template": {"settings": {"number_of_shards": 1, "number_of_replicas": 0,
                            "lifecycle": {"name": "logs-7d"}}}}'
```

| 项 | 作用 |
|---|---|
| `delete min_age: 7d` | 索引**创建**满 7 天后自动删（按天索引等价于"保留 7 天"） |
| `set_priority` | 给索引打优先级，恢复时优先恢复重要的 |
| `number_of_replicas: 0` | 单节点必须 0，否则永远 yellow 且白占空间 |

> 想用 rollover（按大小切）的话，`index` 必须是 `logs-000001` 这种序列形式，
> 而当前 Logstash 输出的是按天索引名，**两者不兼容**——别看到教程就照抄。

**磁盘满了怎么救**（ES 会自动置只读）：

```bash
# ① 删最老的索引（先看会删什么）
kubectl -n elk exec elasticsearch-0 -- curl -s 'localhost:9200/_cat/indices/k8s-logs-*?h=index,pri.store.size&s=index' | head -3
kubectl -n elk exec elasticsearch-0 -- curl -s -X DELETE 'localhost:9200/k8s-logs-2026.12.01'

# ② 解除只读
kubectl -n elk exec elasticsearch-0 -- curl -s -X PUT \
  'localhost:9200/_all/_settings' -H 'Content-Type: application/json' \
  -d '{"index":{"blocks":{"read_only_allow_delete":null}}}'

# ③ 确认恢复写入
kubectl -n elk exec elasticsearch-0 -- curl -s 'localhost:9200/_cat/indices?v' | tail -3
```

> 容量到底能撑多久、要不要扩 PVC，见
> [`elk-elasticsearch-操作与容量规划.md`](elk-elasticsearch-操作与容量规划.md) 第 7 节（带本环境实测数字）。

### 3.4 Kibana：决定「怎么展示」

```yaml
server.host: "0.0.0.0"
elasticsearch.hosts: ["http://elasticsearch.elk.svc:9200"]
elasticsearch.username: "kibana_system"     # 专用账号，别用 elastic
elasticsearch.password: "${KIBANA_PASSWORD}"
server.publicBaseUrl: "https://kibana.corp.local"   # 反代后必须有
```

| 配置 | 作用 | 坑 |
|---|---|---|
| `elasticsearch.hosts` | 连哪个 ES | 写 `localhost` 在 Pod 里必错 |
| `server.publicBaseUrl` | 生成外部链接 | 经 gateway 时必须设，否则分享链接是 `http://0.0.0.0:5601` |
| `kibana_system` 账号 | 权限隔离 | 用 `elastic` 能跑但权限过大 |
| Index Pattern 的时间字段 | 时间筛选依据 | 填成 `timestamp` 而数据是 `@timestamp` → 筛不出东西 |

## 4. 日常任务

### 任务 A：加一个服务的日志采集（用 hints）

在 Deployment 的 Pod 模板加 annotation，不用改 Filebeat：

```yaml
metadata:
  annotations:
    co.elastic.logs/enabled: "true"
    co.elastic.logs/multiline.pattern: '^\d{4}-\d{2}-\d{2}'
    co.elastic.logs/multiline.negate: "true"
    co.elastic.logs/multiline.match: after
```

| annotation | 作用 |
|---|---|
| `co.elastic.logs/enabled` | 开关（`false` 可排除） |
| `multiline.pattern` | 多行日志（Java 堆栈）的起始行正则 |
| `multiline.negate: true` + `match: after` | 「不匹配起始行的，接到上一行后面」 |

**判据**：`kubectl -n elk logs ds/filebeat | grep <pod名>` 出现新的 harvester 启动日志。

### 任务 B：查「某个请求的完整日志」

```bash
kubectl -n elk exec elasticsearch-0 -- curl -s -u elastic:$ELASTIC_PASSWORD \
  'localhost:9200/logs-app-*/_search?pretty' -H 'Content-Type: application/json' -d '{
  "size": 50,
  "sort": [{"@timestamp": "asc"}],
  "query": {"bool": {"must": [
    {"match_phrase": {"message": "trace-id-abc123"}}
  ]}}
}' | jq -r '.hits.hits[]._source | "\(.["@timestamp"]) \(.kubernetes.pod.name) \(.message)"'
```

**用途**：拿到一个 trace id 后，把散在各服务的日志按时间排好。配合 Jaeger 的 trace 看效果最好。

### 任务 C：统计 5xx 数量（做图或告警）

```bash
kubectl -n elk exec elasticsearch-0 -- curl -s -u elastic:$ELASTIC_PASSWORD \
  'localhost:9200/logs-app-*/_search?pretty' -H 'Content-Type: application/json' -d '{
  "size": 0,
  "query": {"bool": {"filter": [
    {"range": {"@timestamp": {"gte": "now-24h"}}},
    {"match_phrase": {"message": "500"}}
  ]}},
  "aggs": {"per_pod": {"terms": {"field": "kubernetes.pod.name.keyword", "size": 10}}}
}' | jq -r '.aggregations.per_pod.buckets[] | "\(.key)\t\(.doc_count)"'
```

### 任务 D：Kibana 里搜不到日志

**按层排查，从下往上**：

```bash
# ① 节点上有没有日志文件
kubectl -n elk exec ds/filebeat -- ls /var/log/containers | head -3

# ② Filebeat 有没有在采
kubectl -n elk logs ds/filebeat --tail=50 | grep -iE 'harvester|error|drop'

# ③ Logstash 收到没
kubectl -n elk logs deploy/logstash --tail=50 | grep -iE 'beats|error'

# ④ ES 有没有写进去
kubectl -n elk exec elasticsearch-0 -- curl -s -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_cat/indices?v' | tail -3

# ⑤ Kibana 索引模式对不对
curl -sk -u elastic:$ELASTIC_PASSWORD https://kibana.corp.local/api/saved_objects/_find?type=index-pattern | jq -r '.saved_objects[].attributes.title'
```

| 断在哪 | 原因 | 修法 |
|---|---|---|
| ① 没文件 | Pod 没输出 / 日志驱动不是 json | 看 `kubectl logs` |
| ② 有 error | 连不上 Logstash | 查 `output.logstash` 地址 |
| ③ 没 beats 连接 | Logstash input 端口错 | 改 5044 |
| ④ 索引不涨 | ES 只读 / 磁盘满 | 任务里的「磁盘满了怎么救」 |
| ⑤ 索引模式错 | 写的 `log-*` 少了 s | 改成 `logs-*` |

### 任务 E：日志量太大，把噪声关掉

```bash
kubectl -n elk get cm filebeat-config -o yaml > /tmp/fb.yaml
# 在 processors 里加：
#   - drop_event:
#       when:
#         or:
#           - equals: {kubernetes.namespace: "kube-system"}
#           - contains: {message: "GET /healthz"}
kubectl -n elk apply -f /tmp/fb.yaml && kubectl -n elk rollout restart ds/filebeat
```

**先量化再删**：

```bash
kubectl -n elk exec elasticsearch-0 -- curl -s -u elastic:$ELASTIC_PASSWORD \
  'localhost:9200/logs-app-*/_search' -H 'Content-Type: application/json' -d '{
  "size":0,"aggs":{"ns":{"terms":{"field":"kubernetes.namespace.keyword","size":10}}}}' \
  | jq -r '.aggregations.ns.buckets[] | "\(.key)\t\(.doc_count)"'
```

**判据**：找出占比最高的命名空间，优先处理那个。

## 5. 权限与角色

| 角色 | 权限 |
|---|---|
| `elastic` 超级用户 | 全部（**只给运维**） |
| `kibana_system` | Kibana 后台 |
| 自定义 `logs_reader` | 只读 `logs-*` |

**建议**：给开发建 `logs_reader` 角色，绑定 `logs-*` 的 `read` 权限，别给 `elastic`。

## 6. 三条红线

1. **不要用 `number_of_replicas: 1`**。单节点集群里副本永远分配不出去，集群永远 `yellow`，还白占一倍空间。
2. **不要不配 ILM 就长期跑**。10Gi 卷在正常业务量下 5~7 天就满，满了 ES 会自动把索引置只读，**日志静默停止**——比报错更危险。
3. **不要让 Logstash 的 grok 失败被忽略**。`_grokparsefailure` 的日志还在，但字段全丢，你按字段搜的时候会「明明有日志却搜不到」。

## 7. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| Kibana 打不开 | `logs deploy/kibana` | 连不上 ES / `publicBaseUrl` 错 |
| 搜不到今天的日志 | `_cat/indices` 看今天的索引 | Filebeat 挂 / 索引模式错 |
| 时间轴全错 | 看 `@timestamp` 与日志内时间 | 缺 `date` filter |
| 字段搜不到 | `_grokparsefailure` 计数 | grok 失败 |
| 集群 red | `_cluster/allocation/explain` | 分片损坏 / 磁盘满 |
| 磁盘满 | `df -h` on PVC | 无 ILM |

四层配置的完整可复制版本、以及从零部署的每一步，见 [`06-排障/ELK使用手册.md`](../06-排障/ELK使用手册.md)。
