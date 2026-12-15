---
title: kubernetes 总览
service: kubernetes
type: design
env: [all]
version: 1.32.13
status: active
owner: Morning
updated: 2026-12-15
---

# kubernetes

入口：`https://192.168.200.12:6443`（API）`　｜　命名空间：`kube-system`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | v1.32.13（containerd 2.4.2，Rocky Linux 10.2） |
| 部署清单 | `manifests/infra/` |
| 依赖 | containerd、calico v3.32.3、CoreDNS v1.11.3、metrics-server v0.7.2 |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 单节点 control-plane `pxe-boot-test-1`，16C/35G |

## 文档索引

### 说明（01-说明/）

- [kubernetes-说明](01-说明/kubernetes-说明.md) — 集群形态（单节点 pxe-boot-test-1）、核心对象、为什么单节点也要懂调度

### 使用（03-使用/）

- [kubernetes-使用手册](03-使用/kubernetes-使用手册.md) — 查 Pod、看事件、扩副本、排 CrashLoop 与 Pending

### 使用与排障（06-排障/）

- [环境体检与容量基线](06-排障/环境体检与容量基线.md) — 单节点集群 pxe-boot-test-1（16C / 36GiB / 64GiB 根盘）的定期体检结论。本文只记录实测数字和判据，不放"应该怎…
- [Helm release 反查与 chart 恢复](06-排障/Helm-release反查与chart恢复.md) — chart 源码/values 丢了但应用还在跑：`helm get` 三件套取值、缓存 tgz 还原 chart、**随机 Secret 不可复现**这个坑（实测 harbor 30 个对象只有 7 处差异）、五种场景决策表与验收命令

### 配置说明（07-配置/）

- [HPA自动扩缩容](07-配置/HPA自动扩缩容.md) — 实测结果：

### 关联与对接（09-对接/）

- [kubernetes-对接](09-对接/kubernetes-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 7 个脚本：安装与变更 3 个、检查 2 个、helm 反查与恢复 2 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [kubernetes-运维手册](10-运维/kubernetes-运维手册.md) — 节点与组件日常巡检、静态 Pod 改动、重启顺序、容量阈值

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径

