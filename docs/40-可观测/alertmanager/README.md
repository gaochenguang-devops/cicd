---
title: alertmanager 总览
service: alertmanager
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# alertmanager

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/alertmanager/` 待确认 |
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

- [告警接入](install/告警接入.md) — 指标采集                   规则判定                     路由/抑制                AI …

### 配置说明（config/）

- [企业微信告警接入教程](config/企业微信告警接入教程.md) — 目标：让 Alertmanager 的 critical 告警同时进企业微信群和钉钉群，warning 仍只进钉钉。全程复用集群里已经在跑的 w…
- [AI告警研判](config/AI告警研判.md) — 用本机 Ollama 上的大模型给 Alertmanager 告警和现场日志做结构化研判：告警进来先看是不是噪声、紧急度多高、下一步查什么；日志…

### 回退方案（rollback/）

- [Alertmanager-回退](rollback/Alertmanager-回退.md) — 全栈最容易回退的组件：无状态、秒切镜像；代价是 silences 丢失需手工重建

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

