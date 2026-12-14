---
title: rancher 总览
service: rancher
type: design
env: [all]
version: 2.13.3
status: active
owner: Morning
updated: 2026-12-14
---

# rancher

入口：`https://rancher.corp.local`　｜　命名空间：`cattle-system`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v2.13.3（chart `rancher-2.13.3`） |
| 部署清单 | `manifests/rancher/`、`scripts/rancher/` |
| 依赖 | cert-manager、ingress-nginx、内置 fleet/turtles |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | Helm 部署；官方不支持降级，回退只能靠 etcd 快照 |

## 文档索引

### 说明（01-说明/）

- [rancher-说明](01-说明/rancher-说明.md) — 图形化管 K8s，rancher-webhook 是它的命门

### 使用（03-使用/）

- [rancher-使用手册](03-使用/rancher-使用手册.md) — 看日志、进容器、改副本、webhook 挂了怎么救

### 安装部署（02-安装/）

- [Rancher部署与汉化](02-安装/Rancher部署与汉化.md) — Rancher 对 K8s 小版本卡得很死，装错大版本会直接不兼容。查支持矩阵后只剩一条线：

### 使用与排障（06-排障/）

- [Rancher使用手册](06-排障/Rancher使用手册.md) — 浏览器输 https://rancher.corp.local。打不开按这个顺序查：

### 版本升级（04-升级/）

- [Rancher-2.13.x升级](04-升级/Rancher-2.13.x升级.md) — helm upgrade + 禁用 --reuse-values；官方不支持降级，唯一退路是 etcd 快照

### 回退方案（05-回退/）

- [Rancher-回退](05-回退/Rancher-回退.md) — 官方不支持降级；分两档：chart 回退与 etcd 快照恢复（后者会回滚整个集群）

### 关联与对接（09-对接/）

- [rancher-对接](09-对接/rancher-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 2 个脚本：安装与变更 2 个、检查 0 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [rancher-运维手册](10-运维/rancher-运维手册.md) — Completed Pod 堆积清理、Fleet 状态、kubeconfig 与访问入口

## 缺口


