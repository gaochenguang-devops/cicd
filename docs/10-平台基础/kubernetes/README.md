---
title: kubernetes 总览
service: kubernetes
type: design
env: [all]
version: 1.32.13
status: active
owner: 高晨光
updated: 2026-12-13
---

# kubernetes

入口：`https://192.168.200.12:6443`（API）`　｜　命名空间：`kube-system`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v1.32.13（containerd 2.4.2，Rocky Linux 10.2） |
| 部署清单 | `manifests/infra/` |
| 依赖 | containerd、calico v3.32.3、CoreDNS v1.11.3、metrics-server v0.7.2 |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 单节点 control-plane `pxe-boot-test-1`，16C/35G |

## 文档索引

### 使用与排障（runbook/）

- [环境体检与容量基线](runbook/环境体检与容量基线.md) — 单节点集群 pxe-boot-test-1（16C / 36GiB / 64GiB 根盘）的定期体检结论。本文只记录实测数字和判据，不放"应该怎…

### 配置说明（config/）

- [HPA自动扩缩容](config/HPA自动扩缩容.md) — 实测结果：

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径

