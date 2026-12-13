---
title: network 总览
service: network
type: design
env: [all]
version: 0.14.9
status: active
owner: 高晨光
updated: 2026-12-13
---

# network

入口：`—（LB 无 UI）`　｜　命名空间：`metallb-system`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | MetalLB v0.14.9；CoreDNS v1.11.3 |
| 部署清单 | `manifests/infra/`、`manifests/gateway/` |
| 依赖 | MetalLB L2 模式、CoreDNS 自定义 `*.corp.local` |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | VIP `192.168.200.201`，南北向统一走 `192.168.200.210:443` |

## 文档索引

### 设计文档（design/）

- [CI-CD网络流量](design/CI-CD网络流量.md) — 开发者 git push ──► GitLab(宿主 systemd, :80) ──► GitLab Runner(宿主 shell exec…

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径
- 无 `runbook/`：日常操作和排障没有依据

