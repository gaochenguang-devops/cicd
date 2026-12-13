---
title: backup 是什么
service: backup
type: guide
env: [dev, test, prod]
version: n/a
status: active
owner: 高晨光
updated: 2026-12-13
paths: scripts/backup/
---

# backup 是什么

## 1. 一句话

**一套「出事之后能把每个系统恢复到某个时间点」的方案**，不是一个软件——它由 etcd 快照、数据库 dump、卷快照、目录打包四类动作组成，散落在各产品的 `05-rollback` 文档里，这里把它们收拢成一张总表。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 集群整体挂了（etcd 损坏、误删 CRD） | 宿主机整机烧毁（本环境只有一台，没有异地副本） |
| 某个产品的数据库被写坏（PG 误删表） | 勒索病毒加密后「恢复干净数据」（备份目录和业务在同一台机器） |
| 升级前留退路（Rancher / OpenProject / ELK） | 秒级 RPO（最快的也是小时级快照） |
| 单文件误删（从 Jenkins home 历史里捞） | 跨机房容灾（单节点集群做不到） |

**必须先接受一个现实**：这套环境是**单节点**，所有备份和业务在同一个 `192.168.200.12` 上。它防的是「误操作 / 升级失败 / 数据写坏」，不防「机器没了」。真要防后者，第一步是把 `/backup` 同步到另一台机器，这一步目前**没做**。

## 3. 在你这套环境里长什么样

四类备份，各有各的粒度：

| 类型 | 备份对象 | 工具 | 粒度 | 恢复代价 |
|---|---|---|---|---|
| 集群状态 | etcd | `etcdctl snapshot save` | 整集群 | 回滚到快照时刻，之后所有写入丢失 |
| 数据库 | 各产品的 PostgreSQL | `pg_dump -Fc` | 单库 | 只丢备份点之后的数据 |
| 卷数据 | Longhorn PVC、hostPath 目录 | Longhorn snapshot / `tar` | 单卷 | 丢快照之后的文件 |
| 应用目录 | Jenkins home、GitLab、OpenProject assets | `tar czf` | 目录 | 丢目录内改动 |

落盘位置：宿主机 `/backup`（挂在 `sde` 盘上，约 95G 可用）。**目前没有自动调度**——所有备份都是手工触发，写在各自产品的文档里。

涉及的产品与它的备份方式：

| 产品 | 备份命令 | 文档 |
|---|---|---|
| 集群 etcd | `etcdctl snapshot save` | [`10-平台基础/kubernetes/06-runbook/环境体检与容量基线.md`](../../kubernetes/06-runbook/环境体检与容量基线.md) |
| Jenkins | `tar czf` 打 `JENKINS_HOME` | [`30-交付流水线/jenkins/05-rollback/Jenkins-回退.md`](../../../30-交付流水线/jenkins/05-rollback/Jenkins-回退.md) |
| OpenProject | `pg_dump` + assets | [`50-业务与组件/openproject/05-rollback/OpenProject-回退.md`](../../../50-业务与组件/openproject/05-rollback/OpenProject-回退.md) |
| Rancher | etcd 快照（唯一退路） | [`50-业务与组件/rancher/05-rollback/Rancher-回退.md`](../../../50-业务与组件/rancher/05-rollback/Rancher-回退.md) |
| ELK | Longhorn 卷快照 | [`40-可观测/elk/05-rollback/ELK-回退.md`](../../../40-可观测/elk/05-rollback/ELK-回退.md) |
| Harbor | `harbor-db` PG dump + registry 卷 | [`30-交付流水线/harbor/README.md`](../../../30-交付流水线/harbor/README.md) |
| GitLab | `gitlab-backup create` | 见 `30-交付流水线/release/` |

## 4. 必须知道的 4 个概念

**RPO（能丢多少）**：从上次备份到出事之间产生的数据会丢。手工备份 = RPO 取决于你上次什么时候想起来做。

**RTO（多久能回来）**：恢复耗时。etcd 恢复约 10 分钟（含重启 apiserver），PG 单库恢复 2~5 分钟，Jenkins home 解包 3~10 分钟。

**一致性备份**：数据库必须「停写或事务一致导出」才算数。`pg_dump` 自带一致性；`tar` 一个正在写的目录**不算**备份（可能拿到半截文件）。所以 Jenkins 要先 `quietDown`，ES 要先停写。

**恢复演练**：没演练过的备份等于没有备份。本手册里每个产品都要求「恢复后跑一遍验证清单」，就是为了让「能不能恢复」变成可验证的事实，而不是信仰。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| 所有产品 | 每个产品都有「备份覆盖」一节，指向本文 |
| Longhorn | 卷快照的提供方，它自己挂了则卷备份也不可用 |
| 宿主机磁盘 | `/backup` 在 `sde` 上；这块盘满了备份就失败，需要监控（见 `storage/06-runbook/磁盘容量治理.md`） |
| 升级流程 | 所有 `04-upgrade` 文档的第 3 节「前置检查」第一步都是备份，不备份不许升 |

## 6. 从哪进去

没有 Web 入口。备份是命令行动作，在 `192.168.200.12` 上执行：

```bash
ls -lh /backup                 # 看现有备份
df -h /backup                  # 看还剩多少空间
```

## 7. 出问题先看哪

| 症状 | 先看 |
|---|---|
| 备份文件是 0 字节 | 磁盘满了 / 命令里的 `--file` 路径不存在 |
| `pg_restore` 报版本不匹配 | dump 用了比目标库更高的 PG 版本，换同版本客户端 |
| etcd 恢复后 apiserver 起不来 | 静态 Pod manifest 未还原、`/var/lib/etcd` 权限错 |
| 恢复了但还是旧数据 | 恢复到的是上一次备份，RPO 内的数据本来就丢了 |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 整体方案、覆盖范围、演练计划 | [`08-design/全栈备份与恢复方案.md`](../08-design/全栈备份与恢复方案.md) |
| 每天怎么做一次备份 | [`03-usage/backup-使用手册.md`](../03-usage/backup-使用手册.md) |
| 某个产品怎么恢复 | 该产品 `05-rollback/` 下的文档 |
