---
title: elk 对接
service: elk
type: interop
env: [all]
version: 8.15.3
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/elk/
---

# elk 对接

## 1 我在链路里的位置

**L5 的日志栈，四件套串成一条单向链。**

```
容器 stdout → /var/log/containers/*.log
                   │ DaemonSet 挂载
                   ▼
              Filebeat（filestream + k8s metadata）
                   │ Beats 5044
                   ▼
              Logstash（json 解析 / date / 瘦身）
                   │ HTTP 9200
                   ▼
              Elasticsearch（k8s-logs-*，ILM 7d）
                   ▲
                Kibana 5601（← gateway ← 用户）
                   ▲
                Grafana（es-main 数据源，日志面板）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 上游 | 全节点容器日志 | hostPath `/var/log/containers` | 唯一数据源 |
| 上游 | kube-apiserver | 443（metadata 查询） | `add_kubernetes_metadata` 用 SA 查 Pod |
| 下游 | Elasticsearch | 9200 | Logstash 写入 |
| 下游 | Kibana | 5601 | 查询 UI |
| 下游 | Grafana | 9200（ES 数据源） | 日志面板 |
| 入口 | gateway | `https://kibana.corp.local`（Basic + Kibana 登录） | → `10.99.63.50:5601` |
| 被监控 | Prometheus | 未接 | 无日志写入速率告警（缺口） |

## 3 对接细节

| 组件 | 配置载体 | 关键项 |
|---|---|---|
| Filebeat | ConfigMap `filebeat-config` | `host: ${NODE_NAME}`、`symlinks: true`、`drop ns=elk`、`output.logstash` |
| Logstash | ConfigMap `logstash-pipeline` | 5044 beats 输入、`skip_on_invalid_json`、date 用 `app.timestamp` |
| Elasticsearch | STS + `elasticsearch.yml` | `discovery.type: single-node`、`number_of_replicas: 0`、ILM 7d |
| Kibana | Deployment env | `ELASTICSEARCH_HOSTS`、`server.publicBaseUrl=https://kibana.corp.local` |

## 4 关键配置

```yaml
# filebeat 必须有的三项（少一项就丢日志或放大 N 倍）
processors:
  - add_kubernetes_metadata:
      host: ${NODE_NAME}          # 只查本节点，防止全集群重复
      default_matchers.enabled: false
      matchers: [{logs_path: {logs_path: "/var/log/containers/"}}]
  - drop_event:
      when: {equals: {kubernetes.namespace: "elk"}}   # 防自噬
```

```conf
# logstash：非 JSON 日志不能整条丢
filter {
  if [message] =~ /^\s*\{/ {
    json { source => "message" target => "app" skip_on_invalid_json => true }
  }
}
```

## 5 自检

```bash
# ① 四个 Pod 都在
kubectl -n elk get pod -o wide
# 看到什么算成功：elasticsearch-0 1/1、kibana、logstash、filebeat(每节点一个) 全 Running

# ② ES 集群状态（单节点 yellow 也算正常，red 不行）
curl -sk -u elastic:$ELASTIC_PASSWORD 'https://elasticsearch.elk:9200/_cluster/health?pretty' | grep status
# 看到什么算成功："status" : "green" 或 "yellow"；red = 分片坏了

# ③ 索引在增长
curl -sk -u elastic:$ELASTIC_PASSWORD 'https://elasticsearch.elk:9200/_cat/indices/k8s-logs-*?v&s=index:desc' | head -3
# 看到什么算成功：最新索引 docs.count 在涨

# ④ Filebeat 有没有读到文件
kubectl -n elk logs ds/filebeat --tail=20 | grep -i 'harvester started' | tail -2
# 看到什么算成功：有 Harvester started

# ⑤ Logstash 有没有报错
kubectl -n elk logs sts/logstash --tail=30 | grep -iE 'error|refused'
# 看到什么算成功：无输出

# ⑥ Kibana 能查
curl -sk -u monitoring:$GATEWAY_BASIC_PASS https://kibana.corp.local/api/status | head -c 120
# 看到什么算成功：返回 {"name":...,"status":{"overall":{"level":"available"}}}
```

## 6 三个高频故障

| 症状 | 根因 | 修 |
|---|---|---|
| 日志重复 N 倍 | `host: ${NODE_NAME}` 丢了 | 补回；重启 DS |
| 日志突然停 | 磁盘满 → 索引只读 | 删旧索引 + 解除 `read_only_allow_delete` |
| Kibana 分享链接是 `0.0.0.0:5601` | `server.publicBaseUrl` 没设 | 设为 `https://kibana.corp.local` 后重启 |

## 7 相关

- [elk 说明](../01-guide/elk-说明.md)
- [ELK 部署与使用](../02-install/ELK日志平台K8s部署与使用.md)
- [ELK 使用手册](../03-usage/elk-使用手册.md)
- [日志与链路对接](../../../70-关联与对接/interop/07-config/日志与链路对接.md)
- [grafana 对接](../../grafana/09-interop/grafana-对接.md)
