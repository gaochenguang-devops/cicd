---
title: network 总览
service: network
type: design
env: [all]
version: 0.14.9
status: active
owner: Morning
updated: 2026-12-14
---

# network

入口：`—（LB 无 UI）`　｜　命名空间：`metallb-system`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | MetalLB v0.14.9；CoreDNS v1.11.3 |
| 部署清单 | `manifests/infra/`、`manifests/gateway/` |
| 依赖 | MetalLB L2 模式、CoreDNS 自定义 `*.corp.local` |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | VIP `192.168.200.201`，南北向统一走 `192.168.200.210:443` |

## 文档索引

### 说明（01-说明/）

- [network-说明](01-说明/network-说明.md) — 三层网络：Calico 容器网、MetalLB 对外 LB、CoreDNS 内网解析

### 使用（03-使用/）

- [network-使用手册](03-使用/network-使用手册.md) — 查 IP 规划、验证 DNS、找 LB 地址、按层排连通性

### 设计文档（08-设计/）

- [CI-CD网络流量](08-设计/CI-CD网络流量.md) — 开发者 git push ──► GitLab(宿主 systemd, :80) ──► GitLab Runner(宿主 shell exec…

### 关联与对接（09-对接/）

- [network-对接](09-对接/network-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 1 个脚本：安装与变更 0 个、检查 1 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [network-运维手册](10-运维/network-运维手册.md) — Calico/CoreDNS/MetalLB 三层巡检、VIP 归属核对、宿主 DNS 污染规避

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径
- 无 `06-排障/`：日常操作和排障没有依据

