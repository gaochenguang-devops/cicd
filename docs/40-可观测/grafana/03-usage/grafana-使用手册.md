---
title: Grafana 使用手册
service: grafana
type: usage
env: [dev, test, prod]
version: 11.3.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/monitoring/
---

# Grafana 使用手册

> 真正要会的只有两件：**面板空了怎么修**、**新加一个图表**。

## 1. 开始之前

```bash
kubectl -n monitoring get pod deploy/grafana          # 1/1 Running
curl -sk -o /dev/null -w '%{http_code}\n' https://grafana.corp.local/api/health   # 200
```

浏览器：`https://grafana.corp.local` → 先过 gateway Basic（`monitoring` / `GATEWAY_BASIC_PASS`）→ 再填 `admin` / `GRAFANA_ADMIN_PASS`。

**判据**：能进首页且默认看板 `Kubernetes 生产总览` 顶部有数字（不是 `No data`）。

## 2. 第一次上手：面板空了，四步定位（5 分钟）

### 第 1 步：先看时间范围

右上角时间选择器。**默认可能是「Last 6 hours」甚至「Last 5 minutes」**。改成 `Last 24 hours`。

**判据**：如果有数据回来了，问题只是时间范围，不用往下查。

### 第 2 步：看数据源通不通

`Connections → Data sources` → 点 `Prometheus` → 底部 `Save & test`。

**看到什么**：`Data source is working` / 报错文本。

| 报错 | 原因 |
|---|---|
| `dial tcp: connection refused` | Service 名/端口错 |
| `context deadline exceeded` | Prometheus 挂了或太慢 |
| `401 Unauthorized` | URL 填了带 Basic Auth 的 gateway 地址 |
| `x509: certificate` | 用了 `https://xxx.corp.local` 而 Pod 里不信任 |

**正确填法**：`http://prometheus.monitoring.svc:9090`（集群内，http，不带认证）。

### 第 3 步：在 Explore 里直接跑这个面板的查询

点面板标题 → `Explore`。这会**带着面板的原始 PromQL 和数据源**打开。

**看到什么**：如果 Explore 里也没数据 → 是指标本身没有；如果 Explore 有数据但面板没有 → 是面板配置（变量、时间、transform）。

### 第 4 步：确认指标名还有没有

```bash
# 在 Prometheus 里查这个指标存不存在
curl -sk --get https://prometheus.corp.local/api/v1/label/__name__/values \
  --data-urlencode 'match[]={job="node-exporter"}' | jq -r '.data[]' | grep filesystem
```

**判据**：指标名在列表里。不在 = exporter 没暴露或被 relabel 丢掉了。

**这一步能区分「指标没了」和「查询写错」**，是最关键的分叉点。

## 3. 日常任务

### 任务 A：修「磁盘与 inode 使用率不显示」

这是本环境实际遇到过的问题。两个面板的查询依赖 `node_filesystem_*` 的标签，**新版 node-exporter 会把 `mountpoint` 放在 `mountpoint` 而不是旧的 `fstype` 维度上**，且容器里的挂载点名字变了。

先在 Explore 里跑：

```promql
node_filesystem_size_bytes{job="node-exporter"}
```

看返回的标签，重点确认 `mountpoint` 和 `device` 的实际值（可能是 `/`、`/data`、`/etc/hosts`、`/run/...`）。

然后按实际标签改查询：

```promql
# 磁盘使用率（按挂载点）
100 - (
  node_filesystem_avail_bytes{job="node-exporter", fstype!~"tmpfs|overlay|squashfs"}
  / node_filesystem_size_bytes{job="node-exporter", fstype!~"tmpfs|overlay|squashfs"} * 100
)

# inode 使用率
100 - (
  node_filesystem_files_free{job="node-exporter", fstype!~"tmpfs|overlay|squashfs"}
  / node_filesystem_files{job="node-exporter", fstype!~"tmpfs|overlay|squashfs"} * 100
)
```

**三个必须加的过滤**：

| 过滤 | 原因 |
|---|---|
| `fstype!~"tmpfs\|overlay\|squashfs"` | 这些是虚拟文件系统，容量为 0 或会算出 100%，会把图拉成一条乱线 |
| `mountpoint!~"/etc/.*\|/run/.*\|/var/lib/kubelet/.*"` | 容器 bind mount，每个 Pod 一个，几百条线挤在一张图上 |
| `job="node-exporter"` | 不加会混进 cAdvisor 的同名指标 |

**改完点面板 → `Edit` → 粘贴 → `Apply`。** 判据：图上出现一条或几条平滑曲线，数值在 0~100 之间。

### 任务 B：面板类型废弃（`Panel plugin not found`）

老看板里的 `singlestat`、`graph` 在 11.x 已移除。修法：

1. 面板 → `Edit` → 右上 `Panel type` 下拉 → 换成 `Stat`（原 singlestat）或 `Time series`（原 graph）
2. `Field` 里设置 `Unit`（如 `percent`）和 `Thresholds`
3. `Apply`

**批量修**：导出看板 JSON，把 `"type":"graph"` 改 `"type":"timeseries"`，`"type":"singlestat"` 改 `"type":"stat"`，再导入。`timeseries` 兼容 `graph` 的 `targets` 结构，一般能直接用。

### 任务 C：新建一个看板

1. 左栏 `Dashboards` → `New` → `New dashboard` → `Add visualization`
2. 选数据源 `Prometheus`
3. 输入 PromQL（可从任务 A 的模板改）
4. 右侧 `Panel options → Title` 起名，`Standard options → Unit` 选单位
5. `Save dashboard` → 起名、选文件夹

**命名规范**（与现有看板一致）：

| 看板 | 内容 |
|---|---|
| `Kubernetes 生产总览` | 节点、Pod、容量、告警数 |
| `业务 RED` | Rate / Error / Duration，按服务 |
| `JVM` | 堆、GC、线程 |
| `CI 流水线` | 构建次数、时长、成功率 |

### 任务 D：把看板存进 Git（防丢）

1. 看板 → `Share` → `Export` → `Save to file`，或 `Dashboard settings → JSON Model` 复制
2. 存到 `docs/40-可观测/grafana/dashboards/<名字>.json`
3. 恢复时 `Dashboards → New → Import → Upload JSON`

**为什么要存**：Grafana 的库在容器里，Pod 重建且没挂 PVC 时看板全丢。**本环境 Grafana 没有独立 PVC**，这条是唯一的兜底。

### 任务 E：加一个变量（下拉筛选）

`Dashboard settings → Variables → New variable`：

| 字段 | 值 |
|---|---|
| Type | Query |
| Data source | Prometheus |
| Query | `label_values(kube_pod_info, namespace)` |
| Name | `namespace` |
| Multi-value | 开 |
| Include All | 开 |

面板里把 `namespace="prod-app"` 改成 `namespace=~"$namespace"`。

**注意 `=~` 而不是 `=`**：多选和 All 都需要正则匹配。

### 任务 F：给告警加标注（在图上看「几点发的告警」）

`Dashboard settings → Annotations → New`：

- Data source: `Prometheus`
- Query: `ALERTS{alertstate="firing"}`
- Title: `{{alertname}}`
- Tags: `{{severity}}`

**效果**：图上方出现红色竖线标记，点开能看到告警名。这比对着时间戳猜快得多。

### 任务 G：Grafana 打不开 / 登录循环

```bash
kubectl -n monitoring logs deploy/grafana --tail=50
kubectl -n monitoring get pod deploy/grafana -o jsonpath='{.status.containerStatuses[0].restartCount}'
```

| 现象 | 原因 | 修法 |
|---|---|---|
| 502 | Pod 没起 / 端口错 | 看 logs |
| 一直回登录页 | `root_url` 与反代路径不一致 | 设 `GF_SERVER_ROOT_URL=https://grafana.corp.local` |
| `too many redirects` | gateway 与 Grafana 都在做认证 | 只留一层，或 gateway 用 `auth_basic` 透传 |
| `database is locked` | SQLite 并发写 | 重启；长期改 PG |

## 4. 权限与角色

| 角色 | 权限 |
|---|---|
| Admin | 全部（含数据源、用户） |
| Editor | 建/改看板 |
| Viewer | 只看 |

**建议**：给业务同学 Viewer，别给 Editor——看板被人随手改坏是高频事故。

## 5. 三条红线

1. **不要把数据源 URL 填成 gateway 域名**。那是给浏览器用的，Pod 里访问会绕一圈还可能 401。一律 `http://<svc>.<ns>.svc:<port>`。
2. **不要在没导出 JSON 的情况下大改看板**。Grafana 没有「撤销」跨会话，改坏了只能重建。
3. **不要把 Grafana 内置告警当主告警用**。本环境告警在 Prometheus + Alertmanager，Grafana 内置告警是另一套，两套并存会出现「同一个问题发两次」或「都不知道发了」。

## 6. 我卡住了去哪查

| 症状 | 命令/操作 | 原因 |
|---|---|---|
| 全部面板 `No data` | 改时间范围 → 测数据源 | 时间 / 源 |
| 单个面板空 | 面板 → Explore | PromQL 或指标名 |
| 磁盘/inode 空 | Explore 跑 `node_filesystem_size_bytes` | 标签过滤不对 |
| `Panel plugin not found` | 换 `timeseries`/`stat` | 老面板类型 |
| 变量下拉是空的 | `label_values(...)` 在 Explore 试 | 指标没数据 |
| 图是锯齿/断点 | 加 `rate[5m]` 或用 `max_over_time` | 抓取间隔与 step 不匹配 |

看板设计规范见 [`08-design/Grafana看板体系.md`](../08-design/Grafana看板体系.md)。
