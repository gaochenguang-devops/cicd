---
title: ELK 运维手册
service: elk
type: ops
env: [dev, test, prod]
version: 8.15.3
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/elk/
---

# ELK 运维手册

> 全站**唯一的日志后端**（Filebeat → Logstash → Elasticsearch → Kibana）。当前 25 个索引、229 万条文档、集群 `green`。它挂了不影响业务，但**出事时你没有日志可查**——那才是最难受的时候。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| ES / Kibana / Logstash / Filebeat 四个组件 | 业务日志的内容与格式 |
| 索引、分片、副本、生命周期 | 各服务的日志级别（应用侧配置） |
| 磁盘水位与清理 | 指标与告警（Prometheus） |
| 采集范围（哪些命名空间） | 链路（Jaeger） |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n elk get pod` | `elasticsearch-0` 1/1、kibana 1/1、logstash 1/1、filebeat 每节点 1 个 | — |
| 2 | 集群健康 | `curl -s http://elasticsearch.elk.svc.cluster.local:9200/_cluster/health?pretty` | `status: green` | `yellow` = 副本分不到（单节点正常）；`red` = 有主分片丢了 |
| 3 | 索引数 | `curl -s 'http://.../_cat/indices?h=index,docs.count,store.size' \| wc -l` | 25 个左右，不无限增长 | 只增不减 = 没配清理 |
| 4 | 磁盘 | `kubectl -n elk exec elasticsearch-0 -- df -h /usr/share/elasticsearch/data` | < 85% | 见 §4（ES 自己会在 92% 停止分配） |
| 5 | Kibana | `curl -s -o /dev/null -w '%{http_code}' http://kibana.elk.svc.cluster.local:5601/api/status` | 200 | 502 = Kibana 没起或 ES 不可达 |
| 6 | 采集是否在跑 | `curl -s 'http://.../_cat/indices?v' \| grep $(date +%Y.%m.%d)` | 今天的索引存在且在增长 | 没有 = Filebeat/Logstash 断了 |

## 3. 组件职责

| 组件 | 干什么 | 挂了什么症状 |
| --- | --- | --- |
| `filebeat`（DaemonSet） | 从节点上读容器 stdout | 新日志不进来，历史还能查 |
| `logstash` | 解析、富化、路由 | Filebeat 缓冲堆积，最终丢日志 |
| `elasticsearch` | 存储与检索 | Kibana 打不开，查询全失败 |
| `kibana` | 查询界面 | 只能 curl API，人肉查 |

## 4. 磁盘水位与清理（最容易撞的墙）

ES 自己在三个水位上做动作（当前配置）：

| 水位 | 值 | ES 行为 |
| --- | --- | --- |
| low | 92% | 不再往该节点分配新分片 |
| high | 95% | 尝试迁移分片（单节点无处可迁） |
| flood_stage | 97% | **索引被设为只读**，写入全失败 |

**清理 + 解只读**：

```bash
# 1) 看哪些索引大
curl -s 'http://.../_cat/indices?v&s=store.size:desc' | head -20

# 2) 删旧索引（按日期，先确认再删）
curl -s -X DELETE 'http://.../filebeat-2026.11.*'

# 3) 如果已经被设为只读，解除
curl -s -X PUT 'http://.../_all/_settings' -H 'Content-Type: application/json' \
  -d '{"index.blocks.read_only_allow_delete": null}'
```

## 5. 索引与分片

| 项 | 现状 | 建议 |
| --- | --- | --- |
| 索引粒度 | 按天（`filebeat-YYYY.MM.dd`） | 保持 |
| 主分片 | 每个索引 1 个（共 41） | 单节点 1 个足够，别调大 |
| 副本 | 0~1 | 单节点设 0，否则永远 `yellow` |
| 保留 | 未配 ILM | 建议 14 天热数据 + 手工删更早的 |
| 字段膨胀 | 未开 `dynamic: strict` | 异常日志会带出新字段，注意 mapping 爆炸 |

配置 ILM（建议后续补）：

```bash
# 建一个 14 天删除的策略
curl -X PUT 'http://.../_ilm/policy/filebeat-14d' -H 'Content-Type: application/json' -d '{
  "policy": {"phases": {"hot": {"actions": {}}, "delete": {"min_age": "14d", "actions": {"delete": {}}}}}
}'
```

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| ES 日志 | `kubectl -n elk logs elasticsearch-0 --tail=200` |
| Logstash | `kubectl -n elk logs deploy/logstash --tail=200`（看 pipeline 是否报错） |
| Filebeat | `kubectl -n elk logs <filebeat-pod> --tail=100` |
| Kibana | `kubectl -n elk logs deploy/kibana --tail=100` |
| 指标 | Prometheus 抓 ES（`elasticsearch_*`）；看板「日志平台」 |

## 7. 安全现状（别以为是安全的）

| 项 | 现状 |
| --- | --- |
| `xpack.security.enabled` | **false**，匿名可读写删 |
| 暴露面 | 只有 ClusterIP（`elasticsearch-nodeport` 这个名字的 Service 类型其实是 ClusterIP），外部不可达 |
| Kibana | 走网关，带 Basic Auth |
| 风险 | 任何能进集群的 Pod 都能删索引 |

开认证是联动改造（ES → Logstash → Filebeat → Kibana → Grafana 数据源），见 `20-入口与安全/security/10-运维/`。

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 全部 |
| 每周 | 看索引增长趋势；删 14 天前的 |
| 每月 | 检查 mapping 是否有字段爆炸；核对磁盘水位 |
| 每季 | 评估是否开 ILM 与认证；升级（见 `04-升级/`） |

## 9. 变更与回退

- 改 Logstash pipeline：改 CM → `rollout restart deploy/logstash`（重启期间日志会缓冲在 Filebeat）
- 改 Filebeat：改 CM → `rollout restart ds/filebeat`
- 回退：见 `05-回退/ELK-回退.md`

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| Kibana 打不开 | `curl ...:5601/api/status` | ES red / Kibana 挂了 |
| 新日志查不到 | `ls` 今天的索引 | Filebeat 断 / Logstash pipeline 报错 |
| 写入报 `cluster_block_exception` | `_cluster/health`、`df -h` | 磁盘到 97%，索引被锁只读 |
| 查询特别慢 | `_cat/indices?s=store.size` | 单索引太大、或一次查了全量 |
| 分片 `UNASSIGNED` | `_cat/shards \| grep UNASSIGNED` | 副本数 > 节点数（单节点正常） |