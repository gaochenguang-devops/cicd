---
title: elk 总览
service: elk
type: design
env: [all]
version: 8.15.3
status: active
owner: Morning
updated: 2026-12-14
---

# elk

入口：`https://kibana.corp.local`　｜　命名空间：`elk`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 8.15.3（ES/Kibana/Logstash/Filebeat 同版本） |
| 部署清单 | `manifests/elk/` |
| 依赖 | Longhorn（PVC `data-elasticsearch-0` 10Gi）、Filebeat DaemonSet |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | ES 为单副本 StatefulSet；未配置 snapshot 仓库，升级前无数据退路 |

## 文档索引

### 说明（01-说明/）

- [elk-说明](01-说明/elk-说明.md) — Filebeat→Logstash→ES→Kibana 四层结构与版本齐平要求

### 使用（03-使用/）

- [elk-使用手册](03-使用/elk-使用手册.md) — 搜日志、逐层配置详解、磁盘满导致只读怎么救
- [elk-elasticsearch-操作与容量规划](03-使用/elk-elasticsearch-操作与容量规划.md) — ES 增删改查全量命令（实跑验证）、查询 DSL 高频用法、按实测数据算容量、8 条优化配置

### 安装部署（02-安装/）

- [ELK日志平台K8s部署与使用](02-安装/ELK日志平台K8s部署与使用.md) — 集群里原本已经有一套 Loki + OTel Collector（monitoring 命名空间），它不是被替换掉的。两者定位不同，本方案是并行…

### 使用与排障（06-排障/）

- [ELK使用手册](06-排障/ELK使用手册.md) — 一句话记住分工：Filebeat 决定采什么，Logstash 决定长什么样，ES 决定怎么存和怎么查，Kibana 决定怎么看。

### 版本升级（04-升级/）

- [ELK-8.15.x升级](04-升级/ELK-8.15.x升级.md) — ES/Kibana/Logstash/Filebeat 四件必须齐平；单节点无滚动，冷停 + 卷快照；无 snapshot 仓库只能卷级备份

### 回退方案（05-回退/）

- [ELK-回退](05-回退/ELK-回退.md) — 日志数据可弃，回退优先保可用：回镜像 + 删除不兼容索引；Kibana saved objects 导出导入

### 关联与对接（09-对接/）

- [elk-对接](09-对接/elk-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 3 个脚本：安装与变更 2 个、检查 1 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [elk-运维手册](10-运维/elk-运维手册.md) — 索引与磁盘水位、只读索引解锁、Filebeat→Logstash→ES 链路巡检

## 缺口


