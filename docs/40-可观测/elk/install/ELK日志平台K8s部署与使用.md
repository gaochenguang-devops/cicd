---
title: ELK 日志平台：K8s 部署、验收与使用
service: elk
type: install
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-13
---

# ELK 日志平台：K8s 部署、验收与使用

> 环境：单节点 K8s（`pxe-boot-test-1`，16C / 36G，IP `192.168.200.12`）
> 版本：Elasticsearch / Kibana / Logstash / Filebeat 全部 **8.15.3**
> 命名空间：`elk`
> 入口：Kibana `https://kibana.corp.local`（经统一网关 gateway，443 + Basic Auth），ES `http://192.168.200.12:30200`
> 状态：四组件 Running，集群 **green**（39 主分片，0 未分配），已入库 **80.7 万条**日志、10 个日索引

---

## 1. 这套 ELK 负责什么

集群里原本已经有一套 **Loki + OTel Collector**（`monitoring` 命名空间），它不是被替换掉的。两者定位不同，本方案是并行部署：

| 维度 | Loki + OTel（已有） | ELK（本篇） |
| --- | --- | --- |
| 存储模型 | 只索引标签，正文压缩块存 | 全文倒排索引，正文可检索 |
| 强项 | 低成本、按 Pod/标签秒级定位 | 全文检索、聚合分析、复杂条件组合 |
| 弱项 | 正文关键字检索、跨字段聚合能力弱 | 资源占用大、写入成本高 |
| 典型用法 | "某个 Pod 最近在报什么错" | "全集群近 1 小时哪些命名空间出现 OOM / 超时关键字" |

一句话：**排障看 Loki，审计与聚合分析看 ELK**。单节点资源有限时，不要让两套都全量采（见第 7 章"成本与取舍"）。

## 2. 架构与数据流

```
容器 stdout (/var/log/containers/*.log)
        │  hostPath 挂载
        ▼
  Filebeat (DaemonSet, 每节点 1 个)
        │  补 kubernetes.* 元数据（namespace/pod/container/node/labels）
        │  Beats 协议 5044
        ▼
  Logstash (Deployment, 1 副本)
        │  解析 JSON 日志 → 覆盖 @timestamp → 补 k8s_src → 丢弃自身命名空间
        ▼
  Elasticsearch (StatefulSet, 1 副本, 10Gi Longhorn PVC)
        │  按天索引 k8s-logs-YYYY.MM.dd + ILM 7 天删除
        ▼
  Kibana (Deployment) → https://kibana.corp.local（gateway 443 反代，带 Basic Auth）
```

选型说明：

- **为什么用 Filebeat 而不是 Fluent Bit**：Filebeat 与 ES/Logstash 同版本同生态，`add_kubernetes_metadata` 一行配置就能把 namespace/pod/container/labels 全打上，不用自己写解析。日志量很大、内存紧张时再换 Fluent Bit。
- **为什么保留 Logstash**：ES 直写（Filebeat → ES）省一层，但字段加工（JSON 展开、时间戳归一、自定义字段）就没地方放。本方案把加工逻辑集中在 Logstash 管道，改管道不用重启 Filebeat。
- **为什么 ES 用 StatefulSet**：数据卷要跟 Pod 绑定（`data-elasticsearch-0`），Pod 重建不能丢索引。

## 3. 版本与环境基线

| 项 | 值 | 备注 |
| --- | --- | --- |
| ES / Kibana / Logstash / Filebeat | 8.15.3 | 四件必须同版本，混版本会踩 API 兼容问题 |
| 镜像仓库 | `192.168.200.12:30090/library/*` | Harbor，`admin / ${HARBOR_ADMIN_PASS}` |
| ES 堆内存 | `-Xms1g -Xmx1g` | 容器 limits 3Gi，堆不要超过 limits 的 50% |
| ES 数据卷 | 10Gi，`longhorn` | PVC `pvc-28d794d2-b766-433e-ae68-941b4f6eb9f9` |
| 索引命名 | `k8s-logs-%{+YYYY.MM.dd}` | Kibana data view 用 `k8s-logs-*` |
| Kibana 语言 | `zh-CN` | `I18N_LOCALE=zh-CN` |
| 宿主机 `vm.max_map_count` | 262144 | ES 硬要求 ≥ 262144，本机本来就满足 |

> **镜像源限制（实测）**：`docker.elastic.co` 在本网络**不可达**（curl 返回 000），所以镜像不能直拉官方源，必须走 Docker Hub 转存 Harbor。另外 `docker.io/library/filebeat` 在 Docker Hub 上**不存在**（404），Filebeat 只在 `docker.io/elastic/filebeat`。

## 4. 安装步骤

全部脚本在 `scripts/elk/`，服务器侧副本在 `/root/.ci/`，清单在 `manifests/elk/`（服务器 `/root/elk/`）。

### 4.1 侦察：确认资源与镜像源

```bash
bash scripts/elk/900-recon.sh     # 节点资源、存储类、已有日志栈
bash scripts/elk/901-registry-check.sh   # 各镜像仓库连通性
bash scripts/elk/902-tag-probe.sh        # 确认 8.15.3 各镜像 tag 存在
```

预期看到 `docker.elastic.co` 探测结果为 `000`，`docker.io` 为 `401`（正常，表示可达需认证）。

### 4.2 转存镜像到 Harbor

```bash
bash scripts/elk/903-mirror-images.sh    # ES / Kibana / Logstash
bash scripts/elk/904-prepare-host.sh     # busybox + filebeat，附 sysctl 检查
```

实测推送尺寸：ES 1216 MB、Logstash 845 MB、Kibana 376 MB、Filebeat 133 MB。脚本内含 `podman login`，日志落在 `/tmp/903.out`、`/tmp/904.out`。

验证：

```bash
curl -s -u admin:${HARBOR_ADMIN_PASS} \
  "http://192.168.200.12:30090/api/v2.0/projects/library/repositories?page_size=50" \
  | python3 -c "import sys,json;[print(r['name']) for r in json.load(sys.stdin)]"
```

### 4.3 放开 Longhorn 磁盘调度阈值（关键前置）

Longhorn 默认 `storage-minimal-available-percentage = 25`，节点磁盘 64G 时等于要求 **≥16.9G 可用**。本机只剩 12.4G，于是 Longhorn 把磁盘标记为 `Schedulable=False`，ES 的 PVC 永远调度不上（Pod 卡在 `Init:0/1`，事件报 `volume is currently in detached state with some un-schedulable replicas`）。

```bash
kubectl -n longhorn-system patch settings storage-minimal-available-percentage \
  --type merge -p '{"value":"10"}'
```

> 注意别改错：`storage-reserved-percentage-for-default-disk`（值 30）是另一个设置，改它没用。

### 4.4 部署四个组件

```bash
bash scripts/elk/905-deploy.sh    # apply 5 个清单 + 等 ES 就绪
```

清单顺序与职责：

| 文件 | 内容 |
| --- | --- |
| `00-namespace.yaml` | `elk` 命名空间 |
| `10-elasticsearch.yaml` | headless Service `elasticsearch`(9200/9300) + NodePort `30200` + StatefulSet（含 `prepare` initContainer） |
| `20-kibana.yaml` | Deployment + ClusterIP（对外入口走 gateway），中文界面，`SERVER_PUBLICBASEURL` 已声明 |
| `30-logstash.yaml` | 管道 ConfigMap + Deployment + Service 5044 |
| `40-filebeat.yaml` | SA/ClusterRole/Binding + ConfigMap + DaemonSet |

ES 的 `prepare` initContainer 做两件事，缺一不可：

```yaml
initContainers:
  - name: prepare
    image: 192.168.200.12:30090/library/busybox:1.36
    securityContext: {runAsUser: 0}
    command: ["sh","-c"]
    args:
      - |
        sysctl -w vm.max_map_count=262144
        # Longhorn 卷属主是 root，而 ES 镜像以 uid 1000 运行，
        # 不 chown 会报 java.nio.file.AccessDeniedException: /usr/share/elasticsearch/data/node.lock
        chown -R 1000:1000 /data
        chmod 775 /data
```

> `39200` 这类 NodePort 会报 `provided port is not in the valid range (30000-32767)`，端口必须落在 30000–32767。

### 4.5 建索引模板与 ILM（必须做，否则 Kibana 聚合会失败）

```bash
bash scripts/elk/910-fix-mapping-rebuild.sh
```

这一步做三件事，都有实际原因：

1. **显式声明 `kubernetes.*` 为 keyword 类型**。不声明就会被动态映射成 `text`，Kibana 里按命名空间过滤/聚合会直接报 `Fielddata is disabled on [kubernetes.namespace]`。
2. **`number_of_replicas: 0`**。单节点集群没有第二个节点放副本，副本数 1 会让索引永远 `yellow`。改成 0 后变 `green`。
3. **挂 ILM 策略 `k8s-logs-7d`**。按天索引会无限增长，10Gi 卷迟早写满；策略是 hot 保留、7 天后 delete。

模板关键片段：

```json
{
  "index_patterns": ["k8s-logs-*"],
  "priority": 300,
  "template": {
    "settings": {
      "number_of_shards": 1,
      "number_of_replicas": 0,
      "refresh_interval": "5s",
      "index.lifecycle.name": "k8s-logs-7d"
    },
    "mappings": {
      "properties": {
        "kubernetes": {
          "properties": {
            "namespace": {"type": "keyword"},
            "pod": {"properties": {"name": {"type": "keyword"}, "uid": {"type": "keyword"}}},
            "container": {"properties": {"name": {"type": "keyword"}}},
            "node": {"properties": {"name": {"type": "keyword"}}}
          }
        },
        "message": {"type": "text"},
        "stream": {"type": "keyword"}
      }
    }
  }
}
```

### 4.6 建 Kibana data view

```bash
curl -sk -u monitoring:'${GATEWAY_BASIC_PASS}' -X POST "https://kibana.corp.local/api/data_views/data_view" \
  -H 'kbn-xsrf: true' -H 'Content-Type: application/json' \
  -d '{"data_view":{"title":"k8s-logs-*","name":"K8s 容器日志","timeFieldName":"@timestamp"}}'
```

返回体里带 `"id":"aaca3c85-..."` 即成功。之后打开 Kibana → Discover，左上角数据视图选择「**K8s 容器日志**」。

## 5. 验收：分五层确认，每层给判据

按层验收比"看 Pod 是不是 Running"靠谱得多：Pod 起来但数据不通的情况很常见（本轮就遇到了三种）。

### 第 1 层：Pod 与 Service

```bash
kubectl -n elk get pods -o wide
kubectl -n elk get svc
```

实测输出：

```
NAME                        READY   STATUS    RESTARTS   AGE
elasticsearch-0             1/1     Running   0          16m
filebeat-454b4              1/1     Running   0          6m58s
kibana-7dcfd4ddd5-trg2x     1/1     Running   0          22m
logstash-7cbffd9658-nbp9n   1/1     Running   0          22m

NAME                     TYPE        CLUSTER-IP      PORT(S)
elasticsearch            ClusterIP   None            9200/TCP,9300/TCP
elasticsearch-nodeport   NodePort    10.111.116.16   9200:30200/TCP
kibana                   ClusterIP   10.99.63.50     5601/TCP
logstash                 ClusterIP   10.111.14.217   5044/TCP
```

### 第 2 层：ES 集群健康

```bash
curl -s http://192.168.200.12:30200/_cluster/health?pretty
```

判据：`"status" : "green"`、`"number_of_nodes" : 1`、`"unassigned_shards" : 0`。

如果看到 `yellow` 且 `unassigned_shards` 等于分片数 → 索引副本数是 1，单节点放不下，按 4.5 改 `number_of_replicas: 0`。

### 第 3 层：索引有数据

```bash
curl -s "http://192.168.200.12:30200/_cat/indices/k8s-logs-*?v&h=health,index,docs.count,store.size"
```

实测（首次部署会把容器文件里的历史日志一起灌进来，所以有多个日期索引）：

```
health index               docs.count store.size
green  k8s-logs-2026.11.25       4195      3.7mb
green  k8s-logs-2026.12.01      22369      8.7mb
green  k8s-logs-2026.12.08     176948     82.7mb
green  k8s-logs-2026.12.10     244630    264.3mb
green  k8s-logs-2026.12.11     315949    177.3mb
```

### 第 4 层：元数据完整

```bash
curl -s "http://192.168.200.12:30200/k8s-logs-*/_search?size=1&sort=@timestamp:desc" \
  | python3 -c "import sys,json;s=json.load(sys.stdin)['hits']['hits'][0]['_source'];print(json.dumps(s.get('kubernetes'),ensure_ascii=False,indent=2))"
```

判据：返回体里有 `namespace` / `pod.name` / `container.name` / `node.name`。如果 `kubernetes` 是 `null`，说明 Filebeat 的元数据处理器没生效（见 8.7）。

### 第 5 层：Kibana 能看能查

浏览器打开 `https://kibana.corp.local`（首次会弹 Basic Auth，`monitoring / ${GATEWAY_BASIC_PASS}`），Discover 里选择「K8s 容器日志」，时间范围「过去 15 分钟」。实测 15 分钟内 16,364 条：

![Discover 全局视图](../../otel/images/elk/elk-discover-overview.png)

按命名空间过滤 `kubernetes.namespace : "prod-app"`，命中 4 条（滚动重启 maven-demo 产生的启动日志）：

![按 prod-app 过滤](../../otel/images/elk/elk-prod-app-filter.png)

展开任意文档，可以看到完整元数据，其中 `container.image.name` 直接带出 CI/CD 发布时的镜像 tag：

![文档字段](../../otel/images/elk/elk-doc-fields.png)

注意 `container.image.name = 192.168.200.12:30090/apps/maven-demo:1.0.9-c18fa270bb5e` 和 `k8s_src = prod-app/maven-demo-7955445dbd-gz8gm` —— 日志里天然带版本号和 Pod 名，查"某个版本发布后有没有异常"不需要额外埋点。

### 资源占用（实测，`kubectl top pod -n elk`）

| 组件 | CPU | 内存 |
| --- | --- | --- |
| elasticsearch-0 | 20m | 1584 Mi |
| kibana | 46m | 592 Mi |
| logstash | 10m | 673 Mi |
| filebeat | 9m | 100 Mi |
| **合计** | **85m** | **约 2.9 Gi** |

单节点 36G 内存里这套占约 3G；CPU 几乎无感。日志写入速率约 3000 条/分钟时，ES 侧 CPU 稳定在 20m 左右。

## 6. 使用教程

### 6.1 基本操作路径

1. 打开 `https://kibana.corp.local`
2. 左侧菜单 → **Discover**（或在搜索框输入 discover）
3. 左上角数据视图选「K8s 容器日志」
4. 右上角时间选择器选范围（快速选项：最近 15 分钟 / 1 小时 / 今天）
5. 中间搜索栏输入 KQL 查询

### 6.2 常用 KQL 查询（直接复制）

```kql
# 某个命名空间
kubernetes.namespace : "prod-app"

# 某个 Pod（前缀匹配，滚动更新后 Pod 名带随机后缀，所以用通配）
kubernetes.pod.name : maven-demo*

# 某个容器 + 排除 sidecar
kubernetes.namespace : "dev-app" and kubernetes.container.name : "maven-demo"

# 全文搜关键字（message 是 text 类型，直接写词就行）
"OutOfMemoryError"

# 错误关键字（大小写敏感用引号，不敏感直接写词）
message : "ERROR" or message : "Exception"

# 只看 stderr
stream : "stderr"

# 组合：近 1 小时 gitlab 命名空间的 5xx
kubernetes.namespace : "gitlab" and message : "500"

# 排除噪音命名空间
not kubernetes.namespace : ("kube-system" or "longhorn-system" or "monitoring")
```

### 6.3 从日志反查部署版本

日志里的 `container.image.name` 带完整 tag，所以"某个版本出问题"可以直接定位：

```kql
container.image.name : *1.0.9-c18fa270bb5e*
```

返回该版本所有副本的全部日志；配合时间范围就能圈定"发布后 10 分钟内有没有异常"。

### 6.4 用直方图看日志量突变

Discover 上方柱状图是日志量随时间分布。发布、Pod 崩溃重启、错误风暴都会在这里出现明显尖峰。点柱状图某一根柱子可以下钻到那个时间段。

### 6.5 保存搜索

查询和列配置好之后，右上角 **保存** → 命名（例如 `prod-app 错误速查`）→ 之后在 **打开** 里一键回到这个视图。团队排障建议固定几个：全集群 ERROR、某服务日志、stderr 速查。

### 6.6 直接走 ES API（脚本化、告警取数）

```bash
# 最近 5 分钟某命名空间的错误条数
curl -s -X POST "http://192.168.200.12:30200/k8s-logs-*/_count" \
  -H 'Content-Type: application/json' -d '{
    "query": {"bool": {"filter": [
      {"range": {"@timestamp": {"gte": "now-5m"}}},
      {"term": {"kubernetes.namespace": "prod-app"}},
      {"match_phrase": {"message": "ERROR"}}
    ]}}
  }'

# 按命名空间统计最近 30 分钟日志量
curl -s -X POST "http://192.168.200.12:30200/k8s-logs-*/_search" \
  -H 'Content-Type: application/json' -d '{
    "size": 0,
    "query": {"range": {"@timestamp": {"gte": "now-30m"}}},
    "aggs": {"ns": {"terms": {"field": "kubernetes.namespace", "size": 10}}}
  }'
```

实测最近 30 分钟分布：`keycloak 8208`、`artifactory 7144`、`monitoring 6534`、`kube-system 4855`、`harbor 3657`。

### 6.7 通过统一网关访问 Kibana（2026-12-11 起：唯一入口）

原来 Kibana 用 NodePort `30601` 直连，问题很直接：**那个口没有任何认证**，而 ELK 的 `xpack.security` 是关的 —— 任何能连到 `192.168.200.12:30601` 的人都能删索引、改模板。现在把入口收进已有的 nginx 网关（`ns gateway`，MetalLB `192.168.200.210`），只留一个域名。

**访问方式**

```
https://kibana.corp.local          浏览器打开，弹一次密码框
用户名 monitoring   口令 ${GATEWAY_BASIC_PASS}
```

（与 Prometheus / Alertmanager / Thanos 共用同一份 htpasswd，secret 名 `gateway/gateway-basic-auth`）

**改了三处，必须一起改**

| 位置 | 改什么 | 为什么 |
| --- | --- | --- |
| `manifests/gateway/20-nginx-config.yaml` | 加一个 `server_name kibana.corp.local` 的 443 server 段 | 网关按 Host 分流，没有这个段就落到默认站点返回 **421** |
| `manifests/gateway/40-coredns-corp-zone.yaml` | `corp.hosts` 里加 `kibana.corp.local` | 集群内 Pod 要能解析（Jenkins 之类回调） |
| 客户端 `hosts` | `192.168.200.210 kibana.corp.local` | 办公网 DNS 被代理劫持，直接解析会得到伪地址 |

加 `server` 段的关键几行（完整版见清单）：

```nginx
server {
    listen 443 ssl;
    server_name kibana.corp.local;
    ssl_certificate     /etc/nginx/tls/tls.crt;
    ssl_certificate_key /etc/nginx/tls/tls.key;
    auth_basic           "corp elk";                        # 叠一层认证，补 ELK 没有的
    auth_basic_user_file /etc/nginx/auth/htpasswd;
    set $backend 10.99.63.50:5601;                          # svc kibana.elk 的 ClusterIP
    location / { proxy_pass http://$backend; }
}
```

> 后端为什么写 **ClusterIP 而不是域名**：nginx 的静态 `upstream` 在启动期解析，后端不存在就直接 `[emerg]` 退出变 CrashLoop；而用 `resolver` + 域名时，本环境 DNS 被主机侧代理干扰，会解析到 `198.18.0.x` 伪地址导致 502。ClusterIP 在 Service 生命周期内稳定。若重建过 Service 导致 IP 变化，跑 `scripts/gateway/432-check-backend-ips.sh` 对齐。

**同时做了两件事，缺了体验会差**

1. **Kibana 加 `SERVER_PUBLICBASEURL`**（`manifests/elk/20-kibana.yaml`）：反代后面不说清对外地址，分享链接、报告、告警里的链接可能拼成 `http://` 或内部地址，首页还会常驻一条"建议配置 server.publicBaseUrl"的告警。值设为 `https://kibana.corp.local`。
2. **把 Service 从 NodePort 收回 ClusterIP**：

```yaml
spec:
  type: ClusterIP
  clusterIP: 10.99.63.50      # 显式钉住，nginx 里按这个 IP 写后端
  ports:
    - {name: http, port: 5601, targetPort: 5601}
```

不收回的话，`IP:30601` 依然能直连、依然绕过认证，前面加的 Basic Auth 等于白加。

**验证（六条，实测结果）**

```bash
kubectl -n elk get svc kibana                       # ClusterIP  10.99.63.50  5601/TCP
curl -s -m 4 -o /dev/null -w "%{http_code}\n" http://127.0.0.1:30601/          # 000（已关闭）
curl -sk -o /dev/null -w "%{http_code}\n" https://kibana.corp.local/app/discover
                                                    # 401（无认证被挡）
curl -sk -u monitoring:'${GATEWAY_BASIC_PASS}' -o /dev/null -w "%{http_code}\n" \
     https://kibana.corp.local/app/discover         # 200
curl -sk -u monitoring:'${GATEWAY_BASIC_PASS}' https://kibana.corp.local/api/status   # available / 8.15.3
kubectl run dnsprobe --rm -i --restart=Never --image=192.168.200.12:30090/library/busybox:1.36 \
  --command -- nslookup kibana.corp.local           # Address: 192.168.200.210
```

**改网关配置的安全动作顺序**（`nginx.conf` 走 subPath，ConfigMap 热更新不会进 Pod）

```bash
# 1) 先在跑着的 Pod 里试语法，语法错就别重启 —— 否则新旧 Pod 一起挂，全站入口中断
bash scripts/gateway/470-check-nginx-conf.sh
# 2) 通过再 apply + 滚动重启
kubectl apply -f manifests/gateway/20-nginx-config.yaml
kubectl -n gateway rollout restart deploy/gateway
kubectl -n gateway rollout status  deploy/gateway --timeout=180s
# 3) 改了 CoreDNS 的 corp.hosts 要重启 coredns 才重读
kubectl -n kube-system rollout restart deploy/coredns
```

**踩到的一个坑（记下来）**：想省事在浏览器地址栏写 `https://monitoring:密码@kibana.corp.local`，页面会白屏，控制台报

```
TypeError: Failed to execute 'fetch' on 'Window':
  Request cannot be constructed from a URL that includes credentials: /translations/.../zh-cn.json
```

浏览器禁止带 userinfo 的 URL 再发 `fetch`，Kibana 前端拉翻译文件就崩了。正确做法是**不带凭据访问**，让浏览器弹系统密码框输一次；用 curl 才用 `-u`。

**验收截图**（经网关打开 Discover，13,990 条，中文界面）：

![经网关访问 Kibana](../../otel/images/elk/elk-gateway-discover.png)

## 7. 运维手册

### 7.1 改 Logstash 管道（最常见的日常操作）

```bash
# 1. 改 manifests/elk/30-logstash.yaml 里的 ConfigMap（管道内容）
# 2. 上传并 apply
scp manifests/elk/30-logstash.yaml root@192.168.200.12:/root/elk/
kubectl apply -f /root/elk/30-logstash.yaml
# 3. 必须显式重启，改 ConfigMap 不会自动触发
kubectl -n elk rollout restart deploy/logstash
kubectl -n elk rollout status deploy/logstash --timeout=180s
```

管道里做了四件事，改之前先看懂：

```ruby
filter {
  # 1) message 是 JSON 就整体展开到 app.*（K8s 组件、结构化应用日志都走这条）
  if [message] =~ /^\{/ { json { source => "message" target => "app" } }
  # 2) 用日志自带的时间戳覆盖采集时间，保证时序准确
  if [app][timestamp] { date { match => ["[app][timestamp]", "ISO8601"] } }
  # 3) 补一个 pod 级标识，方便一眼定位
  mutate { add_field => { "k8s_src" => "%{[kubernetes][namespace]}/%{[kubernetes][pod][name]}" } }
  # 4) 去掉 beats 冗余字段，省空间
  mutate { remove_field => ["agent", "ecs"] }
}
output {
  elasticsearch {
    hosts => ["http://elasticsearch.elk.svc.cluster.local:9200"]
    index => "k8s-logs-%{+YYYY.MM.dd}"
  }
}
```

### 7.2 防止"日志的日志"自激

Filebeat 如果采到 ES/Kibana/Logstash 自己的日志，这些日志写进 ES 又会产生新日志，形成正反馈，能把磁盘打满。两道拦截：

- Filebeat 侧：`drop_event` 丢弃 `kubernetes.namespace == "elk"` 的事件
- Logstash 侧可选兜底：`if [kubernetes][namespace] == "elk" { drop {} }`

验证方法：

```bash
curl -s -X POST "http://192.168.200.12:30200/k8s-logs-*/_count" \
  -H 'Content-Type: application/json' \
  -d '{"query":{"term":{"kubernetes.namespace":"elk"}}}'
# 期望 {"count":0,...}
```

实测为 `0`，拦截生效。

### 7.3 索引生命周期（ILM）

当前策略 `k8s-logs-7d`：hot 阶段设优先级，**7 天后删除**。

```bash
# 查看策略与已挂载的索引
curl -s "http://192.168.200.12:30200/_ilm/policy/k8s-logs-7d?pretty"

# 改保留天数（例如改 30 天）
curl -s -X PUT "http://192.168.200.12:30200/_ilm/policy/k8s-logs-7d" \
  -H 'Content-Type: application/json' -d '{
  "policy": {"phases": {
    "hot":    {"min_age": "0ms", "actions": {"set_priority": {"priority": 100}}},
    "delete": {"min_age": "30d", "actions": {"delete": {}}}
  }}
}'
```

> 按天索引 + 7 天保留，磁盘占用是可预测的：实测约 570 MB / 10 天，即 **日均 50–60 MB**。10Gi 卷在保留 7 天策略下非常宽裕；如果要保留 30 天且日志量涨 5 倍，需要同步扩 PVC（Longhorn 支持在线扩容）。

### 7.4 扩副本（多节点时）

单节点不需要扩，因为副本只能放 0。有第二台节点后：

```bash
# 恢复副本数 1（写入模板后新索引自动生效，老索引要单独改）
curl -s -X PUT "http://192.168.200.12:30200/k8s-logs-*/_settings" \
  -H 'Content-Type: application/json' -d '{"index":{"number_of_replicas":1}}'

# ES 扩到 2 副本需要改 StatefulSet replicas 并去掉 discovery.type=single-node，
# 改成 cluster.initial_master_nodes 与 discovery.seed_hosts —— 这不是改个数字就行，
# 单节点数据要重新分配，属于重建级操作。
```

### 7.5 重建 / 清空日志

```bash
# 删除所有日志索引（注意：ES 默认禁止通配符删除，必须逐个删）
for idx in $(curl -s "http://192.168.200.12:30200/_cat/indices/k8s-logs-*?h=index"); do
  curl -s -X DELETE "http://192.168.200.12:30200/$idx"; echo " deleted $idx"
done

# 重置 Filebeat 采集进度（重新从头读容器日志）
kubectl -n elk delete pod -l app=filebeat --wait=true --timeout=60s
rm -rf /var/lib/filebeat-data/registry /var/lib/filebeat-data/diskqueue
```

### 7.6 日常巡检命令

```bash
kubectl -n elk get pods                          # 组件状态
curl -s 127.0.0.1:30200/_cluster/health          # ES 健康
curl -s "127.0.0.1:30200/_cat/indices/k8s-logs-*?v&h=health,index,docs.count,store.size"
kubectl top pod -n elk                           # 资源
df -h /                                          # 节点磁盘（当前 83%，剩 12G）
kubectl -n elk logs ds/filebeat --tail=30        # 采集侧
kubectl -n elk logs deploy/logstash --tail=30    # 管道侧
```

## 8. 故障排查：本轮真实踩过的 12 个坑

按"现象 → 根因 → 处理"整理，遇到同类问题直接查表。

| # | 现象 | 根因 | 处理 |
| --- | --- | --- | --- |
| 1 | `curl https://docker.elastic.co/v2/` 返回 000 | 该域名在本网络不可达 | 改走 Docker Hub 拉取后 push 到 Harbor |
| 2 | 拉 `docker.io/library/filebeat:8.15.3` 报 404 | Filebeat 不在 Docker Hub 的 `library` 命名空间 | 用 `docker.io/elastic/filebeat:8.15.3` |
| 3 | ES Pod 卡 `Init:0/1`，事件 `FailedAttachVolume ... volume is currently in detached state with some un-schedulable replicas` | Longhorn `storage-minimal-available-percentage=25`，节点可用 12.4G < 16.9G 阈值，磁盘被标 `Schedulable=False` | `kubectl -n longhorn-system patch settings storage-minimal-available-percentage --type merge -p '{"value":"10"}'`，30s 后删 ES Pod 重建 |
| 4 | ES 容器 CrashLoop，日志 `AccessDeniedException: /usr/share/elasticsearch/data/node.lock` | Longhorn 卷属主 root，ES 镜像以 uid 1000 运行 | initContainer 用 root 执行 `chown -R 1000:1000 /data` |
| 5 | Service 创建报 `provided port is not in the valid range (30000-32767)` | NodePort 写成了 39200 | 改成 30200。Kibana 后来（2026-12-11）直接收成 ClusterIP，走 gateway 域名，不再占 NodePort |
| 6 | ES 索引全 `yellow` | 索引副本数 1，单节点没有第二台放副本 | 索引模板 `number_of_replicas: 0`，老索引批量改 settings |
| 7 | Logstash 日志刷 `UnknownHostException: elasticsearch.elk.svc.cluster.local` | ES Pod 尚未 Ready，Service 没有 Endpoint | 自愈：ES 起来后出现 `Restored connection to ES instance`，无需干预。启动顺序上让 Logstash 最后 deploy 可减少噪音 |
| 8 | ES 里文档有 `log.file.path` 但 `kubernetes.*` 全为空 | `add_kubernetes_metadata` 配了 `default_indexers.enabled: false` + `indexers: [pod_uid]` + `matchers: [logs_path]`，两者 key 类型不匹配，永远匹配不到且不报错 | 去掉 indexers 覆盖，只保留 `default_matchers.enabled: false` + `matchers: [logs_path]` |
| 9 | Kibana 聚合/过滤报 `Fielddata is disabled on [kubernetes.namespace]` | 早期索引里 `kubernetes.namespace` 被动态映射成 `text` | 索引模板里显式声明 `keyword`，删索引重建 |
| 10 | 某些命名空间（prod-app、sonar）一条日志都没有 | `ignore_older: 1h` 比对的是 `/var/log/containers/*.log` 这些**软链自身**的 mtime（= 容器创建时间），老容器被整批跳过 | 去掉 `ignore_older`。首次上线会回灌容器生命周期内的历史日志（本轮 80 万条 / 570 MB），属于预期 |
| 11 | `DELETE /k8s-logs-*` 报 `Wildcard expressions or all indices are not allowed` | ES 8 默认 `action.destructive_requires_name=true` | 先 `_cat/indices` 拿名字，循环逐个删 |
| 12 | 改了 Filebeat 的 ConfigMap，行为没变 | ConfigMap 变更不会触发 DaemonSet 滚动更新 | `kubectl -n elk rollout restart ds/filebeat` |

额外一条非错误但要知道的：**Pod 已被删除后残留的容器日志**（`/var/log/containers` 里还留着软链）无法从 apiserver 反查到 Pod，这类事件会缺元数据入库，`kubernetes.namespace` 为空。属于正常边界情况，用 `not _exists_: kubernetes.namespace` 就能筛出来。

## 9. 安全与生产化差距（必须知道的限制）

当前是**内网 demo 级配置**，以下五点在真实生产必须补齐：

| 项 | 现状 | 生产要求 |
| --- | --- | --- |
| 认证 | `xpack.security.enabled=false`，9200 裸奔 | 开 TLS + 内置用户，Kibana 走 HTTPS，RBAC 按团队分配空间 |
| 入口 | ~~NodePort 直暴露~~ → **Kibana 已收进 gateway**（`https://kibana.corp.local` + Basic Auth，30601 已关闭）；ES `30200` 仍是无认证 NodePort，待收敛 | 下一步：ES 也挂网关并叠认证，或开 xpack.security + TLS；NodePort 只留内网调试 |
| 高可用 | ES 单副本、Logstash 单副本、单节点 | ES ≥3 主节点 + 副本 1；Logstash ≥2 副本；跨节点调度 |
| 资源 | 无 requests/limits 精细约束、无 HPA | 按写入量压测定 limits，ES 堆 ≤ 容器内存 50% |
| 留存 | ILM 7 天删除，无冷热分层 | 热节点 SSD + 冷节点 HDD，或接对象存储做快照 |

`vm.max_map_count` 目前是宿主机手工确认的（值 262144）。如果是新节点，部署前必须执行：

```bash
sysctl -w vm.max_map_count=262144
echo 'vm.max_map_count=262144' > /etc/sysctl.d/99-elasticsearch.conf
sysctl --system
```

否则 ES 启动会报 `max virtual memory areas vm.max_map_count [65530] is too low`。

## 10. 成本与取舍：ELK 与 Loki 怎么选

单节点资源就这么点，两套全量采不划算。三种可行策略：

1. **分层采（推荐）**：Loki 保持全量（便宜），Filebeat 只采重点命名空间 —— 给 `40-filebeat.yaml` 的 input 加排除：

   ```yaml
   exclude_files: ['/var/log/containers/.*_(kube-system|monitoring|longhorn-system|cattle-.*)_.*\.log']
   ```

2. **只留一套**：日常排障 90% 的场景 Loki 够用，ELK 留给"必须全文检索/聚合"的场合，用完缩容。
3. **ELK 当审计源**：把 ELK 定位成"保留 30 天、供事后审计与合规查询"，日常看板仍走 Prometheus + Grafana + Loki。

实测这套 ELK 在 3000 条/分钟写入下占 2.9 GiB 内存、85m CPU，单节点扛得住，但**没有余量再放第二套 ES**。

## 11. 文件清单

| 路径 | 说明 |
| --- | --- |
| `manifests/elk/00-namespace.yaml` | 命名空间 |
| `manifests/elk/10-elasticsearch.yaml` | ES StatefulSet + Service + NodePort 30200 |
| `manifests/elk/20-kibana.yaml` | Kibana Deployment + ClusterIP（入口走 gateway `kibana.corp.local`） |
| `manifests/elk/30-logstash.yaml` | 管道 ConfigMap + Deployment + Service |
| `manifests/elk/40-filebeat.yaml` | RBAC + ConfigMap + DaemonSet |
| `scripts/elk/900-recon.sh` | 环境侦察 |
| `scripts/elk/901-registry-check.sh` | 镜像源连通性 |
| `scripts/elk/902-tag-probe.sh` | 镜像 tag 探测 |
| `scripts/elk/903-mirror-images.sh` | ES/Kibana/Logstash 转存 Harbor |
| `scripts/elk/904-prepare-host.sh` | busybox/filebeat 转存 + sysctl 检查 |
| `scripts/elk/905-deploy.sh` | 一键部署四组件 |
| `scripts/elk/906-fix-longhorn.sh` | 修 Longhorn 调度阈值 |
| `scripts/elk/907-finalize.sh` | 索引模板 + ILM + data view + 造流量 |
| `scripts/elk/908-fix-filebeat-meta.sh` | 修元数据处理器配置 |
| `scripts/elk/909-clean-recollect.sh` | 清理旧索引并重采 |
| `scripts/elk/910-fix-mapping-rebuild.sh` | 修 keyword 映射并重建（推荐一键） |
| `scripts/elk/911-demo-traffic.sh` | 造业务流量并回查验证 |

从零重装的顺序：`900 → 901 → 902 → 903 → 904 → 906 → 905 → 910 → 907 → 911`。

最后核对一眼当前状态：

```bash
kubectl -n elk get pods
curl -s 127.0.0.1:30200/_cluster/health | head -c 120
```