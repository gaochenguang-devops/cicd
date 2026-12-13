---
title: ELK 使用手册（傻瓜式）
service: elk
type: runbook
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-11
---

# ELK 使用手册（傻瓜式）

> 对象：第一次接触这套 ELK 的运维/开发。目标读完能自己加采集、改解析、查日志。
> 环境：单节点 K8s，命名空间 `elk`，四个组件都是 **8.15.3**。
> 入口：Kibana `http://192.168.200.12:30601`，ES `http://192.168.200.12:30200`。
> 所有配置片段都来自**当前正在运行**的清单（`manifests/elk/*.yaml`），不是示意写法。

---

## 0. 五分钟看懂这套东西在干什么

### 0.1 四个角色，用快递打个比方

| 组件                | 类比       | 实际职责                                    | 你可以不管它吗          |
| ----------------- | -------- | --------------------------------------- | ---------------- |
| **Filebeat**      | 上门取件的快递员 | 在每台机器上读容器日志文件，贴上"来自哪个命名空间/Pod/容器"的标签，发走 | 不行，它决定**采什么**    |
| **Logstash**      | 分拣中心     | 拆包（JSON 展开）、改地址（时间戳归一）、贴新标签、丢掉没用的填充物    | 可以不部署，但字段加工就没地方做 |
| **Elasticsearch** | 仓库       | 存日志，建倒排索引，让你能"搜关键词"和"做统计"               | 不行，它决定**能查什么**   |
| **Kibana**        | 仓库的查询前台  | 网页界面：输条件、看结果、画图                         | 可以纯用 API，但没人愿意   |

一句话记住分工：**Filebeat 决定采什么，Logstash 决定长什么样，ES 决定怎么存和怎么查，Kibana 决定怎么看。**

### 0.2 一条日志的完整旅程（拿真实例子）

假设 `prod-app` 里的 `maven-demo` 启动时打印了一行：

```
INFO: maven-demo serving on :8080 env=prod
```

它经历的六步：

```
① 容器把它写到 stdout
   → 落到宿主机 /var/log/pods/prod-app_maven-demo-xxx/maven-demo/0.log
   → /var/log/containers/ 下有一个软链指向它

② Filebeat 读这个文件，识别出文件名里的 pod/namespace/container
   → 给事件加上 kubernetes.namespace=prod-app、kubernetes.pod.name=... 等字段

③ Filebeat 通过 5044 端口发给 Logstash
   → 事件此时长这样：{ message: "INFO: ...", kubernetes: {...}, log: {file: {path: ...}} }

④ Logstash 判断不是 JSON（不以 { 开头），跳过 json 解析
   → 补一个 k8s_src = "prod-app/maven-demo-xxx"
   → 删掉 agent.ephemeral_id 这些没用的字段

⑤ Logstash 写入 ES，索引名 k8s-logs-2026.12.11（按天）

⑥ 你在 Kibana 输入 kubernetes.namespace : "prod-app"，看到这行
```

### 0.3 三个地址，别记混

| 地址                            | 是什么           | 什么时候用               |
| ----------------------------- | ------------- | ------------------- |
| `http://192.168.200.12:30601` | Kibana 网页     | 日常查日志               |
| `http://192.168.200.12:30200` | ES 的 HTTP API | 脚本取数、排障第一步、验证数据有没有进 |
| `elk` 命名空间里的 `logstash:5044`  | Beats 接收端口    | 只在改采集链路时会碰到         |

---

## 1. 先看懂日志文件在哪（不明白这层，Filebeat 配置永远看不懂）

### 1.1 文件真实位置

```
/var/log/pods/<namespace>_<pod名>_<podUID>/<容器名>/0.log     ← 真文件
/var/log/containers/<pod名>_<namespace>_<容器名>-<容器ID>.log  ← 软链，指向上面那个
```

自己看一眼就明白了：

```bash
ls -l /var/log/containers/ | grep maven-demo | head -3
```

实测输出（软链 → 真文件）：

```
maven-demo-bb46dcb99-6ljbn_prod-app_maven-demo-5411a46ff5fa....log
  -> /var/log/pods/prod-app_maven-demo-bb46dcb99-6ljbn_eede2435-.../maven-demo/0.log
```

**为什么 Filebeat 要同时挂两个目录**：`/var/log/containers` 里是软链，软链的**目标**在 `/var/log/pods`，只挂前者会读不到内容。

### 1.2 文件名就是元数据（Filebeat 靠它认亲）

以 `maven-demo-bb46dcb99-6ljbn_prod-app_maven-demo-5411a46f....log` 为例，按下划线切成三段：

| 段     | 值                            | 含义                               |
| ----- | ---------------------------- | -------------------------------- |
| 第 1 段 | `maven-demo-bb46dcb99-6ljbn` | Pod 名（StatefulSet 的 Pod 名没有随机后缀） |
| 第 2 段 | `prod-app`                   | 命名空间                             |
| 第 3 段 | `maven-demo-5411a46f...`     | 容器名 + `-` + 容器 ID                |

这就是为什么 Filebeat 里配了 `logs_path` 匹配器就能自动补出 `kubernetes.namespace` / `pod.name` / `container.name`——**不用连 apiserver 查也能解析**（apiserver 只用来补 labels 和 node 信息）。

### 1.3 一条容器日志的原始格式（CRI 格式）

直接 cat 真文件：

```bash
tail -2 /var/log/pods/prod-app_maven-demo-*/maven-demo/0.log
```

实测输出：

```
2026-12-11T12:42:07.446950275+08:00 stderr F Dec 11, 2026 4:42:07 AM com.corp.demo.App main
2026-12-11T12:42:07.446983257+08:00 stderr F INFO: maven-demo serving on :8080 env=prod
```

三段：`<RFC3339 时间戳> <stdout|stderr> <F|P 标记> <应用真正打印的内容>`

Filebeat 的 `parsers: - container: ~` 就是干这件事：把时间戳解析成 `@timestamp`、把 `stdout/stderr` 存进 `stream` 字段、把 `F` 之后的内容作为 `message`。**不配这一行，你的 message 里会带着一长串时间戳前缀，搜索很难受。**

### 1.4 用它验证"应用到底有没有打日志"

这是最高频的排障动作。很多"ELK 收不到日志"其实是应用压根没打：

```bash
# 看文件有没有在变（size 不变就是应用没输出）
ls -l --time-style=+%F_%T /var/log/pods/prod-app_maven-demo-*/maven-demo/0.log
# 看内容
tail -5 /var/log/pods/prod-app_maven-demo-*/maven-demo/0.log
```

实测案例：`maven-demo` 启动后**只打了 2 行**，之后不再输出（它没有 access log）。所以 `prod-app` 在 ES 里长期只有 4 条记录，一度被误判成"采集失败"。判据很简单：**文件没增长 = 应用没打，与 ELK 无关。**

---

## 2. Filebeat 配置详解（日常改动 80% 在这一层）

文件：`manifests/elk/40-filebeat.yaml` 里的 ConfigMap `filebeat-config`。

### 2.1 整体骨架（先看结构再看细节）

```yaml
filebeat.inputs:        # 采什么
  - type: filestream
    ...
processors:             # 采到之后贴什么标签、丢什么
  - add_kubernetes_metadata: ...
  - drop_event: ...
output.logstash:        # 发到哪
  hosts: [...]
queue.disk:             # 发不出去时先攒在哪
  ...
logging.level: info     # 它自己怎么说话
```

### 2.2 `filebeat.inputs` —— 采什么

当前配置（逐行标注作用）：

```yaml
filebeat.inputs:
  - type: filestream              # 8.x 推荐的输入类型，替代已废弃的 log
    id: k8s-container-logs        # 输入的唯一标识，改了等于换了一套采集进度（会重头读）
    enabled: true
    prospector.scanner.symlinks: true
    # ↑ 必须为 true：/var/log/containers/*.log 全是软链，不跟随就一个文件都读不到

    paths:
      - /var/log/containers/*.log  # 只采这个目录，/var/log/pods 是它的目标，不用重复配

    parsers:
      - container: ~
    # ↑ 解析 CRI 格式（时间戳/stdout/内容三段）。不配的话 message 会带时间戳前缀
```

**这一层最容易踩的坑：`ignore_older`**

```yaml
ignore_older: 1h     # ← 不要加！
```

原因（实测）：`ignore_older` 比对的是**软链自身**的 mtime，而软链 mtime 等于容器创建时间。于是所有"创建超过 1 小时"的容器日志被**整批跳过**，表现为 `prod-app`、`sonar` 这些老服务一条日志都没有。当前配置里已删除该项。

> 代价：首次部署会把容器日志文件里的历史内容一并灌进来（本环境实测 80 万条 / 570 MB）。这是**预期行为**，不是 bug。

### 2.3 `processors` —— 贴标签和丢垃圾

**第一个处理器：补 Kubernetes 元数据**

```yaml
processors:
  - add_kubernetes_metadata:
      host: ${NODE_NAME}
      # ↑ 告诉处理器"我在哪台节点上"，只补本节点 Pod 的信息，减少 apiserver 压力

      default_matchers.enabled: false
      matchers:
        - logs_path:
            logs_path: "/var/log/containers/"
      # ↑ 只启用"按文件路径解析"这一个匹配器：
      #   从文件名 xxx_<namespace>_<container>-<id>.log 里直接切出 ns/pod/container
```

**为什么不能用 `indexers: [pod_uid]` 搭配 `matchers: [logs_path]`**（本轮踩过）：
`logs_path` 匹配器提供的是"容器 ID + pod 名"，而 `pod_uid` 索引器只认 pod UID，两者 key 类型对不上 → 永远匹配不到，且**不报错**，结果就是 `kubernetes.*` 全为空。正确做法是保留默认 indexers（container/ip_port），只覆盖 matchers。

它依赖的权限（同一个文件里的 ClusterRole）：

```yaml
rules:
  - apiGroups: [""]
    resources: ["namespaces", "pods", "nodes"]     # 读 Pod 补 labels / 节点名
    verbs: ["get", "watch", "list"]                # 必须有 watch，靠它持续感知 Pod 变化
  - apiGroups: ["apps"]
    resources: ["replicasets"]                     # 从 ReplicaSet 反推 Deployment 名
    verbs: ["get", "list", "watch"]
```

**第二个处理器：把 ELK 自己的日志丢掉**

```yaml
  - drop_event:
      when:
        equals:
          kubernetes.namespace: "elk"
```

不加会怎样：ES/Kibana/Logstash 的日志被采集进来 → 写进 ES 又产生新日志 → **正反馈**，磁盘被自己写满。验证拦截是否生效：

```bash
curl -s -X POST "http://127.0.0.1:30200/k8s-logs-*/_count" \
  -H 'Content-Type: application/json' \
  -d '{"query":{"term":{"kubernetes.namespace":"elk"}}}'
# 期望：{"count":0,...}
```

### 2.4 `output` —— 发到哪

```yaml
output.logstash:
  hosts: ["logstash.elk.svc.cluster.local:5044"]
  loadbalance: true          # 多副本 Logstash 时轮询；单副本写上不影响
  bulk_max_size: 2048        # 一批最多 2048 条，批量大吞吐高但延迟略增
```

如果哪天想省掉 Logstash（不要字段加工了），改成：

```yaml
output.elasticsearch:
  hosts: ["http://elasticsearch.elk.svc.cluster.local:9200"]
  index: "k8s-logs-%{+yyyy.MM.dd}"     # 注意这里是 yyyy 小写，与 Logstash 的 YYYY 不同
```

### 2.5 `queue.disk` —— 发不出去时先攒着

```yaml
queue.disk:
  max_size: 1GB
  path: ${path.data}/diskqueue
```

作用：Logstash 重启、ES 写入阻塞时，事件先落本地磁盘，**不丢**。配合 DaemonSet 里的挂载：

```yaml
volumeMounts:
  - {name: data, mountPath: /usr/share/filebeat/data}
volumes:
  - name: data
    hostPath: {path: /var/lib/filebeat-data, type: DirectoryOrCreate}
```

这样 Pod 重建后队列和采集进度都还在（进度在 `registry/`，队列在 `diskqueue/`）。

### 2.6 看 Filebeat 的监控数字（判断"到底在不在采"）

```bash
 
```

关键指标含义：

| 指标                                 | 含义               | 正常表现                 |
| ---------------------------------- | ---------------- | -------------------- |
| `events.added` / `events.done`     | 这 30 秒新增/处理完的事件数 | 与集群日志量同量级，持续非 0      |
| `pipeline.events.published`        | 已发出的事件数          | 持续非 0；长期为 0 = 出不去    |
| `pipeline.queue.filled.pct`        | 磁盘队列水位           | 常态 < 30%；持续上涨 = 下游堵了 |
| `harvester.open_files` / `running` | 正在读的文件数          | 约等于容器数量（本环境 147）     |

### 2.7 配方：只采指定命名空间（省资源）

单节点资源有限时，别全量采。在 input 里加排除（正则匹配**文件路径**）：

```yaml
    exclude_files:
      - '/var/log/containers/.*_(kube-system|monitoring|longhorn-system|cattle-.*)_.*\.log'
```

改完按 §2.9 生效。

> 反向写法也行：`include_files` 只列要采的命名空间。注意两个同时写时 include 优先。

### 2.8 配方：Java 堆栈合并成一条（多行日志）

Spring 的异常堆栈是多行，默认会拆成 N 条独立日志，检索时上下文全散。合并配置：

```yaml
filebeat.inputs:
  - type: filestream
    id: k8s-container-logs
    prospector.scanner.symlinks: true
    paths: ["/var/log/containers/*.log"]

    parsers:
      - container: ~                    # 先剥 CRI 外壳
      - multiline:                      # 再做多行合并（顺序不能反）
          type: pattern
          pattern: '^\s+(at |\.\.\. )|^\s*$|^Caused by:|^[A-Za-z.]+Exception'
          negate: false                 # false = 匹配 pattern 的行算"续行"
          match: after                  # 续行拼到上一行后面
          max_lines: 500                # 单条最多拼 500 行，防跑飞
          timeout: 5s                   # 5 秒没新行就先把这条发出去
```

要点：

- `parsers` 里的顺序是 `container` 在前、`multiline` 在后（先剥外壳再合并）。
- `negate: false` + `match: after` 是"匹配到的是续行"；如果你的 pattern 用来匹配**首行**（比如 `^\d{4}-\d{2}-\d{2}`），要改成 `negate: true` + `match: after`。
- 合并后整段堆栈在 `message` 一个字段里，Kibana 上一行就能看完。

> 本环境当前**未启用**多行（现有服务日志都是单行 JSON/文本，开了反而增加误合并风险）。按上面改完，用 `curlimages/curl` 之类打一个异常验证：堆栈应当是 1 条文档而不是 N 条。

### 2.9 改完怎么让它生效（**必看，否则你会以为改失败了**）

改 ConfigMap **不会**自动重启 DaemonSet，必须显式滚动：

```bash
# 1) 本地改 manifests/elk/40-filebeat.yaml，然后上传
scp manifests/elk/40-filebeat.yaml root@192.168.200.12:/root/elk/
# 2) apply（更新 ConfigMap）
ssh root@192.168.200.12 'kubectl apply -f /root/elk/40-filebeat.yaml'
# 3) 重启（关键一步）
ssh root@192.168.200.12 'kubectl -n elk rollout restart ds/filebeat'
ssh root@192.168.200.12 'kubectl -n elk rollout status ds/filebeat --timeout=120s'
# 4) 确认新配置真的进容器了
ssh root@192.168.200.12 'kubectl -n elk exec ds/filebeat -- cat /etc/filebeat.yml | head -20'
```

**验证采集是否恢复**（等 30 秒看指标）：

```bash
kubectl -n elk logs ds/filebeat --tail=20 | grep -E "harvester|published"
```

### 2.10 改坏了怎么回滚

```bash
# 看上一个 ConfigMap 版本没有历史，靠两个办法回滚：
# a) 从 git 里恢复 manifests/elk/40-filebeat.yaml 后重新 apply + restart
git -C ~/Desktop/cicd checkout -- manifests/elk/40-filebeat.yaml
# b) 手工把错误行删掉（通常就是那一行配置的问题）
kubectl -n elk rollout undo ds/filebeat   # 只回滚镜像/spec，不回滚 ConfigMap
```

注意 `rollout undo` 对 DaemonSet 只回滚 Pod 模板，**ConfigMap 内容它不管**。真正可靠的回滚是恢复 YAML 文件后重新 apply。

---

## 3. Logstash 配置详解（字段加工都在这一层）

文件：`manifests/elk/30-logstash.yaml` 里的 ConfigMap `logstash-pipeline`（挂到容器 `/usr/share/logstash/pipeline/logstash.conf`）。

### 3.1 三段式：input → filter → output

```
input  { 从哪收 }
filter { 怎么改 }
output { 写到哪 }
```

三段严格按顺序执行，**filter 里多个过滤器的顺序会互相影响**（比如必须先 json 解析，才能用 app.xxx 字段）。

### 3.2 `input.beats` —— 收 Filebeat 的流

```ruby
input {
  beats {
    port => 5044
    client_inactivity_timeout => 300
    # ↑ 客户端 300 秒没心跳就断开，防止僵尸连接占线程
    #   默认 60 秒对网络抖动的环境偏短，Filebeat 重连会有抖动
  }
}
```

对应的 Service/Deployment 端口必须一致（同一文件里）：`Service logstash:5044 → targetPort 5044`，`readinessProbe tcpSocket 5044`。改端口要三处一起改。

### 3.3 `filter.json` —— 把 JSON 日志拆成字段

```ruby
if [message] =~ /^\s*\{/ {
  json {
    source => "message"     # 从 message 字段解析
    target => "app"         # 解析结果放进 app.*（不写会直接铺在顶层，容易和内置字段撞名）
    skip_on_invalid_json => true
    # ↑ 必须开：容器日志里大量是 Spring 启动横幅、堆栈，不是合法 JSON
    #   不开的话每条非 JSON 日志都会被打上 _jsonparsefailure 标签
  }
}
```

效果：一条 K8s 组件日志

```
{"level":"warn","ts":"2026-12-11T14:19:39Z","caller":"etcdserver/util.go:170","msg":"apply request took too long"}
```

变成可查询的结构化字段：

```
app.level = warn
app.msg   = apply request took too long
app.ts    = 2026-12-11T14:19:39Z
```

于是可以写 `app.level : "error"` 这样的精确条件。

### 3.4 `filter.date` —— 用应用自己的时间覆盖采集时间

```ruby
if [app][timestamp] {
  date {
    match => ["[app][timestamp]", "ISO8601"]
    target => "@timestamp"
    tag_on_failure => []
    # ↑ 不给失败打标签：绝大多数事件没有这个字段，打标签会在 _failure 里刷屏
  }
}
```

为什么要做：Filebeat 的时间是**采集时间**，日志里的时间是**产生时间**。ES 按 `@timestamp` 分索引，Kibana 按它排序。容器重启后一次性吐出积压日志时，两者能差几分钟到几小时，不归一就会出现"日志明明打了，按时间查不到"。

> 字段名映射因应用而异：本文用 `app.timestamp`；如果你们应用打的是 `@timestamp` 或 `time`，改 `match` 里的路径即可。

### 3.5 `filter.mutate` —— 最常用的万能工具

当前用了两个能力：

```ruby
# 拼接一个新字段：来源标识，比嵌套字段好读、好做 terms 聚合
if [kubernetes][namespace] {
  mutate { add_field => { "k8s_src" => "%{[kubernetes][namespace]}/%{[kubernetes][pod][name]}" } }
}

# 瘦身：每个事件都带、检索完全用不到
mutate { remove_field => ["[agent][ephemeral_id]", "[agent][id]", "[agent][version]", "[ecs][version]"] }
```

`mutate` 的能力速查：

| 能力    | 写法                                     | 典型用途           |
| ----- | -------------------------------------- | -------------- |
| 加字段   | `add_field => { "env" => "prod" }`     | 打环境标记          |
| 删字段   | `remove_field => ["[host][name]"]`     | 瘦身             |
| 改名    | `rename => { "old" => "new" }`         | 统一字段命名         |
| 类型转换  | `convert => { "cost" => "float" }`     | 数字字段要能比大小      |
| 字符串替换 | `gsub => ["message", "\d{11}", "***"]` | 脱敏手机号          |
| 转小写   | `lowercase => ["app.level"]`           | 统一 ERROR/error |
| 去空白   | `strip => ["message"]`                 | 清理尾部空格         |

### 3.6 配方：解析非 JSON 的文本日志（grok）

很多应用打的是 `2026-12-11 14:19:39 WARN  [order-service] 下单失败 userId=123` 这种格式，用 grok 切开：

```ruby
grok {
  match => {
    "message" => "%{TIMESTAMP_ISO8601:app.time} %{LOGLEVEL:app.level}\s+\[%{DATA:app.service}\]\s+%{GREEDYDATA:app.msg}"
  }
  tag_on_failure => ["_grokparsefailure"]   # 解析失败的会带这个标签，方便挑出来
}
```

调试 grok 的最快办法（不重启 Logstash）：先在线下试正则，或者在 Kibana Dev Tools 里试；确认能切出字段再改管道。切失败的文档筛法：

```kql
tags : "_grokparsefailure"
```

### 3.7 配方：解析 `key=value` 形式的日志

```
level=error user_id=123 cost=45ms path=/api/order
```

```ruby
kv {
  source => "message"
  target => "kv"
  field_split => " "
  value_split => "="
}
```

结果：`kv.level=error`、`kv.user_id=123`、`kv.cost=45ms`、`kv.path=/api/order`。

### 3.8 配方：脱敏（手机号、身份证、token）

```ruby
mutate {
  gsub => [
    "message", "1[3-9]\d{9}", "1**********",
    "message", "(?i)(token|password|secret)=\S+", "\1=***"
  ]
}
```

顺序建议放在所有解析之后（`mutate` 要在 filter 段末尾），否则先脱敏会把要解析的内容打坏。

### 3.9 `output.elasticsearch` —— 写到哪

```ruby
output {
  elasticsearch {
    hosts => ["http://elasticsearch.elk.svc.cluster.local:9200"]
    index => "k8s-logs-%{+YYYY.MM.dd}"
    # ↑ 按天分索引。YYYY 是大写（Logstash 的 joda 语法），写 yyyy 会变成"周-年"语义，容易错

    manage_template => true
    template_overwrite => false
    # ↑ 让 Logstash 装它自带的 ECS 模板，但不覆盖已有的。
    #   我们的模板（priority 300）优先，所以字段类型以我们的为准

    retry_initial_interval => 2
    retry_max_interval => 60
    # ↑ 写 ES 失败时指数退避重试，2 秒起、最长 60 秒，避免雪崩
  }
  stdout { codec => dots }
  # ↑ 每条事件打一个点，排障时能直观看到"有没有在流动"；生产可删
}
```

### 3.10 改管道的标准流程（含验证）

```bash
# 1) 改 manifests/elk/30-logstash.yaml 的 ConfigMap → 上传
scp manifests/elk/30-logstash.yaml root@192.168.200.12:/root/elk/
# 2) apply + 重启（ConfigMap 变更不触发滚动）
kubectl apply -f /root/elk/30-logstash.yaml
kubectl -n elk rollout restart deploy/logstash
kubectl -n elk rollout status deploy/logstash --timeout=180s
# 3) 看管道有没有语法错误（关键）
kubectl -n elk logs deploy/logstash --tail=40 | grep -iE "error|fail|Pipeline started"
```

**健康状态长这样**：

```
[INFO ][logstash.javapipeline    ][main] Pipeline started {"pipeline.id"=>"main"}
[INFO ][logstash.agent           ] Pipelines running {:count=>1, :running_pipelines=>[:main]}
```

**有语法错误会直接退出**，Pod 反复重启，日志里能看到 `Expected one of [ ... ] at line N, column M` —— 按行号改。

验证某条日志真的被加工了（造一条再查）：

```bash
# 从容器里打一条已知内容
kubectl -n prod-app exec deploy/maven-demo -- sh -c 'echo "MANUAL-TEST-$(date +%s)" > /proc/1/fd/1'
sleep 8
curl -s -X POST "http://127.0.0.1:30200/k8s-logs-*/_search" -H 'Content-Type: application/json' \
  -d '{"size":1,"query":{"match_phrase":{"message":"MANUAL-TEST"}},"_source":["@timestamp","message","k8s_src"]}'
```

### 3.11 性能参数（日志量涨了才需要动）

```yaml
env:
  - {name: LS_JAVA_OPTS, value: "-Xms512m -Xmx512m"}   # 堆大小，当前 512M
  - {name: XPACK_MONITORING_ENABLED, value: "false"}   # 关自带监控上报，省内存少索引
resources:
  requests: {cpu: 200m, memory: 768Mi}
  limits:   {cpu: "1", memory: 1536Mi}
```

调优口诀：**先加 `pipeline.workers`（默认 = CPU 核数），再加 `pipeline.batch.size`（默认 125），最后才加堆。** 堆超过 50% 容器内存会 OOMKilled，当前 512M 堆 / 1536M limit 有余量。

---

## 4. Elasticsearch 配置详解

文件：`manifests/elk/10-elasticsearch.yaml`。

### 4.1 为什么是单节点，以及"yellow 不是故障"

```yaml
env:
  - {name: discovery.type, value: single-node}
```

- `single-node` 让它跳过选主流程直接可用，**不需要**配 `cluster.initial_master_nodes`。
- 单节点时索引副本无处分配。如果索引副本数是 1，集群会一直是 `yellow`。当前索引模板设了 `number_of_replicas: 0`，所以是 **green**。
- 想改多节点：不是把 replicas 调大就行，要拆掉 `single-node` 换成种子节点列表，属于重建级操作。

### 4.2 每个环境变量的作用

| 变量                                              | 值               | 作用 / 为什么这么设                                                     |
| ----------------------------------------------- | --------------- | --------------------------------------------------------------- |
| `discovery.type`                                | `single-node`   | 单节点免选主                                                          |
| `xpack.security.enabled`                        | `false`         | 内网 demo 关掉认证与 TLS，省证书分发。**生产必须开**                               |
| `xpack.security.enrollment.enabled`             | `false`         | 关掉首次启动的 enrollment token 流程（跟随上一条）                              |
| `xpack.ml.enabled`                              | `false`         | 关闭机器学习模块，省 300–500 MB 内存                                        |
| `ES_JAVA_OPTS`                                  | `-Xms1g -Xmx1g` | 堆固定 1G（初始=最大，避免动态扩缩引发停顿）。**规则：堆 ≤ 容器 limit 的 50%**，当前 limit 3Gi |
| `cluster.routing.allocation.disk.watermark.low` | `92%`           | 磁盘用量到 92% 后不再往该节点分配新分片                                          |
| `...watermark.high`                             | `95%`           | 到 95% 开始把分片迁走                                                   |
| `...watermark.flood_stage`                      | `97%`           | 到 97% 索引被强制 **read-only**，日志直接写不进来                              |

> 默认值是 85 / 90 / 95。日志场景磁盘涨得快，一碰 85% 就开始报错，所以放宽到 92/95/97。**但放宽不是解决**：长期要靠 §4.6 的 ILM 控制容量。

### 4.3 initContainer 干的两件事（缺一不可）

```yaml
initContainers:
  - name: prepare
    image: 192.168.200.12:30090/library/busybox:1.36
    securityContext: {runAsUser: 0}     # 必须 root，否则改不了属主
    command: ["sh","-c"]
    args:
      - |
        v=$(cat /proc/sys/vm/max_map_count)
        echo "vm.max_map_count=$v"
        if [ "$v" -lt 262144 ]; then
          echo "ERROR: 请在宿主机执行 sysctl -w vm.max_map_count=262144" >&2
          exit 1
        fi
        chown -R 1000:1000 /data
        chmod 775 /data
```

1. **校验 `vm.max_map_count ≥ 262144`**：ES 用 mmap 读索引，低于这个值启动会报 `max virtual memory areas vm.max_map_count [65530] is too low`。宿主机落盘方式：
   
   ```bash
   echo 'vm.max_map_count=262144' > /etc/sysctl.d/99-elasticsearch.conf && sysctl --system
   ```
2. **把数据目录属主改成 1000**：Longhorn 卷属主是 root，而 ES 镜像以 uid 1000 运行。不改就是 `AccessDeniedException: /usr/share/elasticsearch/data/node.lock`。

### 4.4 索引模板：为什么必须手写 mapping

```bash
curl -s "http://127.0.0.1:30200/_index_template/k8s-logs?pretty"
```

核心是这段（决定了 Kibana 里怎么查）：

```json
"mappings": {
  "properties": {
    "@timestamp": {"type": "date"},
    "message":    {"type": "text"},
    "stream":     {"type": "keyword"},
    "kubernetes": {
      "properties": {
        "namespace": {"type": "keyword"},
        "pod":       {"properties": {"name": {"type": "keyword"}, "uid": {"type": "keyword"}}},
        "container": {"properties": {"name": {"type": "keyword"}}},
        "node":      {"properties": {"name": {"type": "keyword"}}}
      }
    }
  }
}
```

不写会怎样：ES 自动把 `"prod-app"` 映射成 `text`（带分词），于是：

- Kibana 按命名空间过滤能用（match），但**做柱状图/聚合会报** `Fielddata is disabled on [kubernetes.namespace]`
- 精确值过滤 `term` 查不到（见 §6.4 实测）

### 4.5 `app.*` 的动态字段：已加 keyword 子字段

JSON 日志展开后会产生几十上百个 `app.xxx` 字段，无法逐个声明。当前模板里加了动态模板（**已生效，实测验证**）：

```json
"dynamic_templates": [
  {
    "app_strings_as_keyword": {
      "path_match": "app.*",
      "mapping": {
        "type": "text",
        "fields": {"keyword": {"type": "keyword", "ignore_above": 512}}
      }
    }
  }
]
```

效果（实测，新建索引写入 `app.custom_field` 后查 mapping）：

```
app.custom_field: type=text sub=['keyword']
app.level:        type=text sub=['keyword']
```

意思是：`app.level` 用 `app.level : "error"` 做全文匹配，用 `app.level.keyword : "error"` 做**精确匹配/聚合**。

> 只对**新建索引**生效，历史索引不改。想让老索引也有，需要 reindex（见 §7.7）。

### 4.6 ILM：防止把磁盘写满

```bash
curl -s "http://127.0.0.1:30200/_ilm/policy/k8s-logs-7d?pretty"
```

当前策略：hot 阶段设优先级 → **7 天后 delete**。索引模板里通过 `index.lifecycle.name: k8s-logs-7d` 自动挂载。

容量估算（实测）：约 50–60 MB/天（当前日志量下），7 天 ≈ 400 MB，10Gi 卷非常宽裕。日志量翻 10 倍就要改保留天数或扩卷：

```bash
# 改保留 30 天
curl -s -X PUT "http://127.0.0.1:30200/_ilm/policy/k8s-logs-7d" -H 'Content-Type: application/json' -d '{
  "policy": {"phases": {
    "hot":    {"min_age": "0ms", "actions": {"set_priority": {"priority": 100}}},
    "delete": {"min_age": "30d", "actions": {"delete": {}}}
  }}
}'
```

分片与副本（模板里）：

| 设置                   | 值    | 原因                                     |
| -------------------- | ---- | -------------------------------------- |
| `number_of_shards`   | 1    | 单日索引只有几十 MB，1 个分片足够；分片多了反而增加开销         |
| `number_of_replicas` | 0    | 单节点无处放副本，设 1 会永久 yellow                |
| `refresh_interval`   | `5s` | 默认 1s 太频繁，5s 降低写入开销，代价是"写入后最多 5 秒才能搜到" |

### 4.7 必会的 ES 运维 API（背下来能省很多时间）

```bash
ES=http://127.0.0.1:30200

curl -s $ES/_cluster/health?pretty                     # 集群健康（green/yellow/red）
curl -s "$ES/_cat/indices/k8s-logs-*?v&h=health,index,docs.count,store.size"   # 索引清单
curl -s "$ES/_cat/nodes?v"                             # 节点与磁盘
curl -s "$ES/k8s-logs-*/_count"                        # 总条数
curl -s "$ES/k8s-logs-*/_mapping?pretty" | head -40    # 字段类型（查不到字段时先看这里）
curl -s "$ES/_cat/aliases?v"                           # 别名（ILM 会建）
curl -s "$ES/_ilm/explain/k8s-logs-2026.12.11?pretty"  # 某索引的生命周期状态
curl -s -X DELETE "$ES/k8s-logs-2026.11.25"            # 删单个索引（不能用通配符删！）
```

**删除索引的坑**：ES 8 默认 `action.destructive_requires_name=true`，`DELETE /k8s-logs-*` 会报 `Wildcard expressions or all indices are not allowed`。必须拿到具体名字逐个删：

```bash
for idx in $(curl -s "http://127.0.0.1:30200/_cat/indices/k8s-logs-*?h=index"); do
  curl -s -X DELETE "http://127.0.0.1:30200/$idx"; echo " deleted $idx"
done
```

---

## 5. Kibana 配置与界面操作

### 5.1 环境变量逐个说

| 变量                                          | 值                                                 | 作用                                                              |
| ------------------------------------------- | ------------------------------------------------- | --------------------------------------------------------------- |
| `ELASTICSEARCH_HOSTS`                       | `http://elasticsearch.elk.svc.cluster.local:9200` | 连哪个 ES；用 Service 名而非 IP，ES 重建后不用改                               |
| `SERVER_HOST`                               | `0.0.0.0`                                         | 监听所有网卡（容器内必须是 0.0.0.0）                                          |
| `SERVER_NAME`                               | `kibana.corp.local`                               | 显示名，也会出现在 `/api/status` 里                                       |
| `XPACK_SECURITY_ENABLED`                    | `false`                                           | 与 ES 保持一致；开着但 ES 没开会导致登录死循环                                     |
| `XPACK_ENCRYPTEDSAVEDOBJECTS_ENCRYPTIONKEY` | `elk-demo-32bytes-key-000000000000`               | 保存对象（搜索、看板）的加密密钥，**至少 32 位**；生产要换成随机值且不能丢，丢了历史 saved object 解不开 |
| `TELEMETRY_OPTIN`                           | `false`                                           | 关使用数据上报                                                         |
| `I18N_LOCALE`                               | `zh-CN`                                           | 中文界面                                                            |

`strategy: Recreate`（不是 RollingUpdate）：单副本 + 本地缓存，滚动更新会出现两个实例抢同一份缓存，没意义。

### 5.2 data view 是什么，为什么必须先建

**data view = 告诉 Kibana "查哪些索引、用哪个字段当时间轴"**。不建的话 Discover 打开是空的，即使 ES 里有 80 万条数据。

当前已有的（通过 API 建）：

```bash
curl -s -X GET "http://192.168.200.12:30601/api/data_views" -H 'kbn-xsrf: true' | head -c 300
```

配置项含义：

| 项               | 值            | 说明                                |
| --------------- | ------------ | --------------------------------- |
| `title`         | `k8s-logs-*` | 索引通配符，匹配所有按天索引，**新的一天自动包含**，不用每天改 |
| `name`          | `K8s 容器日志`   | 界面上显示的名字                          |
| `timeFieldName` | `@timestamp` | 时间轴字段；写错会导致"时间范围过滤无效"             |

重建或新建：

```bash
curl -s -X POST "http://192.168.200.12:30601/api/data_views/data_view" \
  -H 'kbn-xsrf: true' -H 'Content-Type: application/json' \
  -d '{"data_view":{"title":"k8s-logs-*","name":"K8s 容器日志","timeFieldName":"@timestamp"}}'
```

### 5.3 Discover 界面逐块解释

打开 `http://192.168.200.12:30601/app/discover` 后，从上到下的顺序看：

| 位置   | 元素                 | 作用                        |
| ---- | ------------------ | ------------------------- |
| 左上   | 数据视图下拉（「K8s 容器日志」） | 切换查哪批索引                   |
| 中上   | 查询输入框（KQL）         | 写过滤条件，回车生效                |
| 右上   | 时间选择器（「过去 15 分钟」）  | **最容易忘的一步**：查不到数据先看这里     |
| 上方   | 直方图                | 日志量随时间分布，尖峰=发布/崩溃/错误风暴    |
| 左侧   | 字段列表（393 个可用字段）    | 点字段名可看 Top 5 值；点"+"加为列    |
| 中间   | 文档表格               | 一行一条日志，点左侧箭头展开全部字段        |
| 表格右上 | 排序字段               | 默认按 `@timestamp` 倒序（最新在上） |
| 表格右上 | 显示选项               | 调整行高、每页条数（默认 100）         |

### 5.4 提高效率的五个操作

1. **固定要看的列**：左侧字段点「+」把 `kubernetes.namespace`、`kubernetes.pod.name`、`message` 加成列，比每次展开快得多。
2. **保存搜索**：条件配好后点右上「保存」→ 命名（如 `prod-app 错误速查`）→ 以后在「打开」里一键回到这个视图。
3. **看某字段的分布**：左侧点字段名 → 弹出 Top 5 值 → 点某个值即"加到当前查询"。
4. **看上下文的日志**：展开某条文档 → 「查看周围文档」，能看到同一时段前后发生了什么（排障神器）。
5. **分享给别人**：右上「共享」→ 生成短链，或者直接复制浏览器地址（Kibana 会把查询条件编码在 URL 里）。

### 5.5 字段列表里的三个标记

| 标记          | 含义           | 影响                  |
| ----------- | ------------ | ------------------- |
| `#` 或 `t`   | text（分词）     | 只能全文匹配，不能精确值过滤/聚合   |
| `t` 旁边的 `k` | keyword（不分词） | 可以精确过滤、可以做聚合（柱状/饼图） |
| 齿轮          | 数字/日期/布尔     | 可以按范围、比大小           |

看到字段标 `t`（text）却想用它做聚合时，改用它的 `.keyword` 子字段（本环境 `kubernetes.*` 已经是 keyword，`app.*` 已配 keyword 子字段）。

---

## 6. 查询日志：从零到会查

### 6.1 两套查询语言，分工明确

|      | KQL（Kibana Query Language）                                | DSL（Elasticsearch Query DSL）       |
| ---- | --------------------------------------------------------- | ---------------------------------- |
| 用在哪  | Kibana 顶部搜索框                                              | `curl _search`、脚本、告警取数             |
| 写法   | `kubernetes.namespace : "prod-app" and message : "ERROR"` | JSON 嵌套 `{"query":{"bool":{...}}}` |
| 强项   | 快、短、能模糊搜                                                  | 精确控制、支持聚合、分页、脚本                    |
| 学习成本 | 10 分钟                                                     | 需要理解 bool/filter/must              |

**先会 KQL（覆盖 90% 日常工作），需要统计数字时用 DSL。**

### 6.2 KQL 语法速查

| 想做的事   | 写法                                                 | 说明                          |
| ------ | -------------------------------------------------- | --------------------------- |
| 字段等于某值 | `kubernetes.namespace : "prod-app"`                | 值里有 `-` `/` 空格时必须加双引号       |
| 全文搜关键词 | `"OutOfMemoryError"`                               | 不写字段名 = 在 `message` 等文本字段里搜 |
| 通配     | `kubernetes.pod.name : maven-demo*`                | Pod 名带随机后缀，必须用 `*`          |
| 与      | `a and b`                                          | 也可写 `a && b`                |
| 或      | `a or b`                                           | 也可写 `a \|\| b`              |
| 非      | `not kubernetes.namespace : "elk"`                 |                             |
| 组合优先级  | `(a or b) and c`                                   | 括号必须显式写                     |
| 字段存在   | `kubernetes.namespace : *`                         | 用来找"缺元数据"的日志                |
| 字段不存在  | `not kubernetes.namespace : *`                     |                             |
| 范围     | `log.offset >= 1000`                               | 数值/日期字段                     |
| 多值     | `kubernetes.namespace : ("prod-app" or "dev-app")` |                             |
| 大小写    | `message : "error"` 默认不区分                          | 要精确就查 `.keyword`            |

> 重要：KQL 对 `text` 字段是**分词匹配**，不是精确匹配。所以 `k8s_src : "prod-app/maven-demo-abc"` 可能命中很多条（因为被 `/` 切成两个词分别匹配）。要精确匹配请用 `.keyword` 子字段，或在 DSL 里用 `term`。

### 6.3 二十个真实场景（直接复制进搜索框）

**按来源定位**

```kql
# 1. 某个命名空间
kubernetes.namespace : "prod-app"

# 2. 某个服务（Deployment 名 + 通配，滚动更新后自动跟着走）
kubernetes.pod.name : maven-demo*

# 3. 只看主容器，排除 Istio 注入的 sidecar
kubernetes.namespace : "dev-app" and kubernetes.container.name : "maven-demo"

# 4. 只看 sidecar（看 mTLS、路由转发是否有异常）
kubernetes.container.name : "istio-proxy"

# 5. 某台节点的全部日志
kubernetes.node.name : "pxe-boot-test-1"

# 6. 排除噪音命名空间（日常最常用）
not kubernetes.namespace : ("kube-system" or "longhorn-system" or "monitoring" or "elk")
```

**按错误定位**

```kql
# 7. 错误关键字（大小写都试）
message : "ERROR" or message : "Exception"

# 8. 只看 stderr（很多程序把异常写 stderr）
stream : "stderr" and kubernetes.namespace : "prod-app"

# 9. OOM / 内存相关
message : "OutOfMemoryError" or message : "Cannot allocate memory"

# 10. 连接类问题
message : ("Connection refused" or "timeout" or "no such host")

# 11. 结构化日志里的等级（app.* 来自 JSON 日志解析）
app.level : "error"

# 12. 针对性的错误信息（精确短语，避免 "error" 命中 "errorHandler"）
message : "panic: runtime error"
```

**按发布版本定位（这套 CI/CD 的杀手锏）**

```kql
# 13. 某次发布的所有日志（镜像 tag 里带 commit）
container.image.name : *1.0.9-c18fa270bb5e*

# 14. 发布后 30 分钟内该版本的错误
container.image.name : *1.0.9-c18fa270bb5e* and message : "ERROR"

# 15. 两个版本对比：先看两个 Pod 名，再分别查
kubernetes.pod.name : (maven-demo-7955445dbd* or maven-demo-bb46dcb99*)
```

**按时间与数据质量**

```kql
# 16. 某次故障时间窗口（配合右上时间选择器一起用）
@timestamp >= "2026-12-11T14:00:00.000Z" and @timestamp <= "2026-12-11T14:30:00.000Z"

# 17. 找缺失元数据的日志（Filebeat 采集异常时会有）
not kubernetes.namespace : *

# 18. 找解析失败的事件（grok/json 没匹配上）
tags : "_jsonparsefailure" or tags : "_grokparsefailure"

# 19. 只找业务打印的内容，排除 K8s 组件
not kubernetes.namespace : ("kube-system" or "monitoring" or "longhorn-system")

# 20. 大日志排查：某条特别长的日志（排查是谁在刷屏）
message : * and kubernetes.pod.name : *
```

### 6.4 为什么 `term` 查不到？——text 与 keyword 的实测证据

这是新手最容易被卡住的地方。本轮在真实数据上做了对照（脚本 `scripts/elk/912-verify-query-semantics.sh`）：

| 序号  | 查询                                                        | 字段类型    | 结果      | 结论                              |
| --- | --------------------------------------------------------- | ------- | ------- | ------------------------------- |
| A1  | `term {"k8s_src":"prod-app/maven-demo-7955445dbd-gz8gm"}` | text    | **0 条** | text 被分词后不存在这个"完整词"，term 永远匹配不到 |
| A2  | `match_phrase {"k8s_src":"..."}`                          | text    | **2 条** | 分词匹配才有效                         |
| A3  | `term {"kubernetes.namespace":"prod-app"}`                | keyword | **4 条** | keyword 原样存储，term 精确命中          |
| A4  | `match {"container.image.name":"*1.0.9-c18fa270bb5e*"}`   | text    | **4 条** | 通配能绕过分词问题，但性能差                  |

**记住这张表就够了**：

- 想**做统计/画图/精确等于** → 字段必须是 `keyword`（或用 `.keyword` 子字段）
- 想**全文搜关键词** → 字段是 `text` 正好
- 分不清字段类型时，查一下：`curl -s "$ES/k8s-logs-*/_mapping?pretty" | grep -A2 namespace`

本环境字段类型现状（实测，`_mapping`）：

| 字段                          | 类型                | 能做什么                      |
| --------------------------- | ----------------- | ------------------------- |
| `@timestamp`                | date              | 时间范围、排序、按时间聚合             |
| `message`                   | text              | 全文搜索                      |
| `kubernetes.namespace`      | **keyword**       | 精确过滤 + 聚合 ✅               |
| `kubernetes.pod.name`       | **keyword**       | 精确过滤 + 聚合 ✅               |
| `kubernetes.container.name` | **keyword**       | 精确过滤 + 聚合 ✅               |
| `kubernetes.node.name`      | **keyword**       | 精确过滤 + 聚合 ✅               |
| `kubernetes.pod.uid`        | **keyword**       | 同上                        |
| `kubernetes.pod.ip`         | ip                | 按 IP 段过滤                  |
| `stream`                    | **keyword**       | 只看 stdout/stderr          |
| `log.file.path`             | **keyword**       | 按文件定位                     |
| `k8s_src`                   | text              | 只能 match，不能 term/聚合 ⚠️    |
| `container.image.name`      | text              | 只能 match（带通配），不能精确 ⚠️     |
| `app.*`                     | text + `.keyword` | 两个都能用（`.keyword` 做精确/聚合）✅ |

想把 `k8s_src` 也变成 keyword：改索引模板加一条显式 mapping（新索引生效），或在 Logstash 里改用 `mutate` 直接拼一个 keyword 字段。

### 6.5 DSL 查询模板（逐段解释）

**最小可用查询**：

```bash
curl -s -X POST "http://127.0.0.1:30200/k8s-logs-*/_search" \
  -H 'Content-Type: application/json' -d '{
  "size": 5,
  "sort": [{"@timestamp": "desc"}],
  "query": {"match_all": {}},
  "_source": ["@timestamp", "kubernetes.namespace", "message"]
}'
```

各字段作用：

| 键         | 作用                                              |
| --------- | ----------------------------------------------- |
| `size`    | 返回几条（默认 10，最大 10000；要更多用 scroll 或 search_after） |
| `sort`    | 排序，`desc` 最新在前                                  |
| `query`   | 过滤条件，`match_all` = 全都要                          |
| `_source` | 只返回这些字段，减少网络传输（生产必写）                            |
| `from`    | 跳过前 N 条，做分页（`from+size` ≤ 10000）                |

**组合条件（实际工作里 90% 用它）**：

```json
{
  "size": 20,
  "sort": [{"@timestamp": "desc"}],
  "query": {
    "bool": {
      "filter": [
        {"range": {"@timestamp": {"gte": "now-30m"}}},
        {"term":  {"kubernetes.namespace": "prod-app"}}
      ],
      "must": [
        {"match_phrase": {"message": "ERROR"}}
      ],
      "must_not": [
        {"term": {"kubernetes.container.name": "istio-proxy"}}
      ]
    }
  },
  "_source": ["@timestamp", "kubernetes.pod.name", "message"]
}
```

`bool` 四件套的区别（很重要）：

| 子句         | 是否算相关性得分 | 是否缓存   | 用在哪                             |
| ---------- | -------- | ------ | ------------------------------- |
| `filter`   | ❌ 不算     | ✅ 缓存，快 | **精确条件都放这里**（term/range/exists） |
| `must`     | ✅ 算      | ❌      | 需要相关性排序的全文搜索                    |
| `must_not` | ❌        | ✅      | 排除条件                            |
| `should`   | ✅        | ❌      | "或者"，配 `minimum_should_match`   |

实践建议：**日期范围、命名空间、容器名一律放 `filter`**，又快又准；只有真正要按相关度排的全文搜索才放 `must`。

**常用查询类型速查**：

```json
{"term":  {"kubernetes.namespace": "prod-app"}}                    // keyword 精确
{"match_phrase": {"message": "apply request took too long"}}       // 短语（词序固定）
{"match": {"message": "error timeout"}}                            // 分词后 OR
{"wildcard": {"kubernetes.pod.name": "maven-demo-*"}}              // 通配（慢，少用）
{"range": {"@timestamp": {"gte": "now-1h", "lte": "now"}}}          // 时间/数值范围
{"exists": {"field": "kubernetes.namespace"}}                       // 字段存在
{"prefix": {"k8s_src": "prod-app/"}}                               // 前缀
```

### 6.6 聚合分析：从"查日志"到"看趋势"

聚合（aggregation）是 ES 相对 Loki 的核心优势。三个最常用的：

**① 按命名空间统计日志量（找刷屏的）**

```bash
curl -s -X POST "http://127.0.0.1:30200/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{
  "size": 0,
  "query": {"range": {"@timestamp": {"gte": "now-30m"}}},
  "aggs": {"by_ns": {"terms": {"field": "kubernetes.namespace", "size": 10}}}
}'
```

实测输出（本环境最近 30 分钟）：

```
keycloak 8208 / artifactory 7144 / monitoring 6534 / kube-system 4855 / harbor 3657
```

**② 按小时看趋势（找突增时间点）**

```bash
curl -s -X POST "http://127.0.0.1:30200/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{
  "size": 0,
  "query": {"range": {"@timestamp": {"gte": "now-6h"}}},
  "aggs": {"per_hour": {"date_histogram": {"field": "@timestamp", "fixed_interval": "1h"}}}
}'
```

**③ 统计有多少个不同 Pod 在打日志（判断覆盖范围）**

```bash
curl -s -X POST "http://127.0.0.1:30200/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{
  "size": 0,
  "aggs": {"pods": {"cardinality": {"field": "kubernetes.pod.name"}}}
}'
```

`size: 0` 是必须的：只要聚合结果，不要文档正文，速度快很多。

### 6.7 导出查询结果

**少量结果**（< 1 万条）：Kibana 右上「共享」→「CSV 报告」，或在 Discover 表格里选中行复制。

**程序化导出**（推荐，稳定）：

```bash
# 导出最近 1 小时某命名空间的日志到 jsonl
curl -s -X POST "http://127.0.0.1:30200/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{
  "size": 1000, "sort": [{"@timestamp":"asc"}],
  "query": {"bool": {"filter": [
    {"range": {"@timestamp": {"gte": "now-1h"}}},
    {"term": {"kubernetes.namespace": "prod-app"}}
  ]}},
  "_source": ["@timestamp","kubernetes.pod.name","message"]
}' | python3 -c "
import sys,json
for h in json.load(sys.stdin)['hits']['hits']:
    print(json.dumps(h['_source'], ensure_ascii=False))
" > /tmp/prod-app.log
wc -l /tmp/prod-app.log
```

> 超过 1 万条要用 `search_after` 翻页（`scroll` 已不推荐）。日志归档一般不做全量导出，直接看 Kibana 或按需查。

---

## 7. 常见任务配方（照着做，不用自己设计）

### 7.1 新增一个服务的日志采集

**通常什么都不用做**：Filebeat 是全容器采集，新 Pod 起来自动就有日志。验证：

```bash
kubectl -n <新命名空间> get pod
# 等 10 秒，然后在 Kibana 查
kubernetes.namespace : "<新命名空间>"
```

如果查不到，按 §8 的顺序排。

### 7.2 只想采某些命名空间（省磁盘）

见 §2.7，用 `exclude_files`。改完必须 `rollout restart ds/filebeat`。

### 7.3 让非 JSON 日志也能按字段查

见 §3.6 grok。三步：写 grok → 重启 Logstash → 用 `tags : "_grokparsefailure"` 检查有没有解析失败。

### 7.4 Java 异常堆栈合并

见 §2.8。注意这是**采集端**的事，Logstash 再做多行合并已经太晚（数据已被拆散）。

### 7.5 日志脱敏

见 §3.8。放在 filter 段最后，避免破坏后续解析。

### 7.6 给日志打业务标签

场景：想让某命名空间的日志带上"业务线=订单"，方便按业务聚合。

方案 A（Logstash 侧，最灵活）：

```ruby
if [kubernetes][namespace] == "prod-app" {
  mutate { add_field => { "biz_line" => "order" } }
}
```

方案 B（Filebeat 侧，更早）：

```yaml
processors:
  - add_fields:
      when:
        equals:
          kubernetes.namespace: "prod-app"
      target: ""
      fields:
        biz_line: "order"
```

加完记得在索引模板里把 `biz_line` 声明为 keyword，否则无法聚合。

### 7.7 历史索引补新字段类型（reindex）

改了模板只影响新索引。让老索引也吃到新 mapping：

```bash
# 1) 建新索引（带上新模板）
curl -s -X PUT "http://127.0.0.1:30200/k8s-logs-2026.12.10-v2"
# 2) 搬家
curl -s -X POST "http://127.0.0.1:30200/_reindex?wait_for_completion=false" \
  -H 'Content-Type: application/json' -d '{
  "source": {"index": "k8s-logs-2026.12.10"},
  "dest":   {"index": "k8s-logs-2026.12.10-v2"}
}'
# 3) 验证条数一致后删旧索引、把别名指过去
curl -s "http://127.0.0.1:30200/k8s-logs-2026.12.10-v2/_count"
```

> 日志类数据一般不 reindex（成本高、价值低），直接让新索引带新 mapping 即可。这里留着备查。

### 7.8 清空所有日志重来

```bash
# 1) 删索引（不能用通配符，逐个删）
for idx in $(curl -s "http://127.0.0.1:30200/_cat/indices/k8s-logs-*?h=index"); do
  curl -s -X DELETE "http://127.0.0.1:30200/$idx"; echo " deleted $idx"
done
# 2) 重置 Filebeat 采集进度（会重头读容器日志）
kubectl -n elk delete pod -l app=filebeat --wait=true --timeout=60s
rm -rf /var/lib/filebeat-data/registry /var/lib/filebeat-data/diskqueue
# 3) 等 1 分钟看新索引
watch -n5 'curl -s "http://127.0.0.1:30200/_cat/indices/k8s-logs-*?v&h=index,docs.count"'
```

### 7.9 改日志保留天数

见 §4.6。

### 7.10 接一个新的日志来源（比如宿主机 syslog）

Filebeat 加一个 input：

```yaml
filebeat.inputs:
  - type: filestream
    id: host-syslog
    paths: ["/var/log/messages", "/var/log/secure"]
    fields:
      log_type: host-syslog      # 打标记，方便区分来源
    fields_under_root: true
```

同时 DaemonSet 要挂 `/var/log`（hostPath），Logstash 的输出索引可以按 `log_type` 分流到不同索引（`index => "host-logs-%{+YYYY.MM.dd}"` + 条件判断）。

---

## 8. 排障速查：日志没进来，按顺序查五步

**永远按这个顺序查，不要跳步。** 每步都有明确判据。

### 第 1 步：应用到底有没有打日志（最常见原因）

```bash
ls -l --time-style=+%F_%T /var/log/pods/<ns>_<pod>_*/<container>/0.log
tail -3 /var/log/pods/<ns>_<pod>_*/<container>/0.log
```

判据：文件大小/时间在变 = 应用在打；不动 = **应用没打，与 ELK 无关**，去查应用本身。

### 第 2 步：Filebeat 有没有读这个文件

```bash
kubectl -n elk logs ds/filebeat --tail=50 | grep -E "harvester|prod-app|<你的pod名>"
```

判据：`harvester.open_files` 有值且在增加；日志里出现你关心的文件名。

### 第 3 步：Filebeat 有没有发出去

```bash
kubectl -n elk logs ds/filebeat --tail=20 | grep -o '"queue":{[^}]*}'
```

判据：`pipeline.events.published` 持续增长。若长期为 0 且 `queue.filled.pct` 一路涨 → 下游（Logstash）不通。

### 第 4 步：Logstash 有没有收、有没有写

```bash
kubectl -n elk logs deploy/logstash --tail=40
```

关注三类信息：

| 日志内容                                               | 含义         | 处理                             |
| -------------------------------------------------- | ---------- | ------------------------------ |
| `Pipeline started` / `Pipelines running`           | 正常         | 继续下一步                          |
| `Restored connection to ES instance`               | 曾经断过，已自动恢复 | 无需处理                           |
| `Could not connect to ES` / `UnknownHostException` | ES 不可达     | 查 ES Pod 与 Service             |
| `Expected one of [...] at line N`                  | 管道语法错误     | 按行号改配置                         |
| `_jsonparsefailure` 大量出现                           | JSON 解析失败  | 检查 `skip_on_invalid_json` 是否开着 |

### 第 5 步：ES 里有没有、能不能查到

```bash
curl -s "http://127.0.0.1:30200/_cat/indices/k8s-logs-*?v&h=health,index,docs.count"
curl -s -X POST "http://127.0.0.1:30200/k8s-logs-*/_search" -H 'Content-Type: application/json' \
  -d '{"size":1,"sort":[{"@timestamp":"desc"}],"_source":["@timestamp","kubernetes.namespace","message"]}'
```

判据：索引 docs.count 在增长、能查到最新文档。

**如果 ES 有数据但 Kibana 查不到**，问题在查询侧，检查三件事：

1. 时间选择器是不是「过去 15 分钟」（最常见）；
2. 数据视图是不是「K8s 容器日志」；
3. 查询条件里的字段名是否拼错（`kubernetes.namespace` 不是 `namespace`）。

### 高频故障对照表

| 现象                                 | 根因                             | 处理                                                                                             |
| ---------------------------------- | ------------------------------ | ---------------------------------------------------------------------------------------------- |
| 某个命名空间一条日志都没有                      | `ignore_older` 把老容器日志跳过了       | 删除 `ignore_older`，重启 DS                                                                        |
| 有文档但 `kubernetes.*` 全空             | 元数据处理器配置错（indexer/matcher 不匹配） | 只保留 `logs_path` matcher，重启 DS                                                                  |
| Kibana 聚合报 `Fielddata is disabled` | 字段被动态映射成 text                  | 索引模板显式声明 keyword，重建索引                                                                          |
| 索引全 yellow                         | 副本数 1 但只有单节点                   | 模板设 `number_of_replicas: 0`                                                                    |
| ES Pod 卡 `Init:0/1`                | Longhorn 磁盘可用量低于阈值             | 改 `storage-minimal-available-percentage=10`                                                    |
| ES 反复重启 `AccessDeniedException`    | 数据卷属主不是 1000                   | initContainer `chown -R 1000:1000 /data`                                                       |
| 改了 Filebeat 配置没反应                  | ConfigMap 变更不触发 DaemonSet 滚动   | `kubectl -n elk rollout restart ds/filebeat`                                                   |
| 磁盘涨到 97% 后写不进去                     | flood_stage 触发索引只读             | 删旧索引 / 改 ILM / 扩卷；紧急时 `PUT /index/_settings -d '{"index.blocks.read_only_allow_delete":null}'` |
| Kibana 打开白屏/加载不出                   | 后端 ES 没就绪                      | `curl :30601/api/status` 看状态；`kubectl logs deploy/kibana`                                      |

---

## 9. 变更纪律与一页速查卡

### 9.1 改任何配置的固定动作（四条，别省）

1. **先备份**：`cp manifests/elk/40-filebeat.yaml /tmp/40-filebeat.yaml.bak`
2. **改本地文件**，不要直接 `kubectl edit`（改了没记录，Pod 重建就丢）
3. **apply + restart + 等 rollout 完成**（ConfigMap 类必须 restart）
4. **验证三件事**：Pod Running、指标在动、Kibana 能查到新数据

### 9.2 配置文件在哪

| 组件            | 配置载体                              | 改完怎么生效                                      |
| ------------- | --------------------------------- | ------------------------------------------- |
| Filebeat      | ConfigMap `filebeat-config`       | `apply` + `rollout restart ds/filebeat`     |
| Logstash      | ConfigMap `logstash-pipeline`     | `apply` + `rollout restart deploy/logstash` |
| Elasticsearch | StatefulSet 的 env / 索引模板（API）     | env 要 `apply`（会重建 Pod）；模板直接 PUT             |
| Kibana        | Deployment 的 env / data view（API） | env 要 `apply`；data view 直接 POST             |

### 9.3 一页速查

```
【入口】
Kibana    http://192.168.200.12:30601
ES API    http://192.168.200.12:30200

【最常用命令】
kubectl -n elk get pods                                    # 四个组件
curl -s 127.0.0.1:30200/_cluster/health                    # 集群健康
curl -s "127.0.0.1:30200/_cat/indices/k8s-logs-*?v&h=health,index,docs.count,store.size"
kubectl -n elk logs ds/filebeat --tail=30                  # 采集侧
kubectl -n elk logs deploy/logstash --tail=30              # 管道侧
kubectl top pod -n elk                                     # 资源

【改配置三步】
kubectl apply -f /root/elk/<文件>.yaml
kubectl -n elk rollout restart <ds/filebeat|deploy/logstash>
kubectl -n elk rollout status <同上> --timeout=120s

【最常用查询】
kubernetes.namespace : "prod-app"
kubernetes.pod.name : maven-demo*
message : "ERROR"
not kubernetes.namespace : ("kube-system" or "monitoring" or "longhorn-system")

【判断标准】
索引 green + docs 在涨 + Kibana 能查到 = 链路正常
索引 yellow = 副本数问题（单节点设 0）
查不到先看时间选择器（默认过去 15 分钟）
```

### 9.4 这份手册之外的文档

| 想知道                                   | 看哪                                       |
| ------------------------------------- | ---------------------------------------- |
| 怎么从零部署这套 ELK（含镜像转存、Longhorn 阈值、12 个坑） | `docs/04-可观测与告警/ELK日志平台K8s部署与使用.md`      |
| 和 Loki 怎么分工、要不要都留                     | 同上，§10                                   |
| 生产化还缺什么（TLS、认证、高可用）                   | 同上，§9                                    |
| 告警怎么接                                 | `docs/04-可观测与告警/告警接入.md`、`企业微信告警接入教程.md` |

### 9.5 配套验证脚本

```bash
bash scripts/elk/912-verify-query-semantics.sh   # 验证 text/keyword 查询差异 + 动态模板
bash scripts/elk/911-demo-traffic.sh             # 造流量并回查，验证链路活着
```
