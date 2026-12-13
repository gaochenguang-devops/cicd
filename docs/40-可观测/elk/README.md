---
title: elk 总览
service: elk
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# elk

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/elk/` 待确认 |
| 依赖 | 待填 |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 待填 | | |
| test | 待填 | | |
| prod | 待填 | | |

> 环境差异只写进本表，不要把同一篇文档复制成四份。

## 文档索引

### 安装部署（install/）

- [ELK日志平台K8s部署与使用](install/ELK日志平台K8s部署与使用.md) — 集群里原本已经有一套 Loki + OTel Collector（monitoring 命名空间），它不是被替换掉的。两者定位不同，本方案是并行…

### 使用与排障（runbook/）

- [ELK使用手册](runbook/ELK使用手册.md) — 一句话记住分工：Filebeat 决定采什么，Logstash 决定长什么样，ES 决定怎么存和怎么查，Kibana 决定怎么看。

### 回退方案（rollback/）

- [ELK-回退](rollback/ELK-回退.md) — 日志数据可弃，回退优先保可用：回镜像 + 删除不兼容索引；Kibana saved objects 导出导入

## 缺口


