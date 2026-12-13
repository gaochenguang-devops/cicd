---
title: backup 使用手册
service: backup
type: usage
env: [dev, test, prod]
version: n/a
status: active
owner: 高晨光
updated: 2026-12-13
paths: scripts/backup/
---

# backup 使用手册

> 读者假设：会 `ssh`、会复制粘贴命令、不知道 `pg_dump` 是什么。
> 全部命令在 `192.168.200.12` 上执行，先 `ssh root@192.168.200.12`。

## 1. 开始之前

```bash
df -h /backup          # 必须 > 5G 可用，否则先清理
ls -lh /backup | tail  # 看上次备份的时间
```

**判据**：`/backup` 有 5G 以上空间才开始。空间不足时备份会写出 0 字节文件，比不备份更危险（让你误以为有备份）。

## 2. 第一次上手：10 分钟做一次全量备份

按顺序执行，每步都有「看到什么算成功」。

### 第 1 步：etcd 快照（最关键，集群的根）

```bash
ETCDCTL_API=3 etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /backup/etcd-$(date +%F-%H%M).db
```

**看到**：`Snapshot saved at /backup/etcd-2026-12-13-2215.db`

验证（必做）：

```bash
ETCDCTL_API=3 etcdctl snapshot status /backup/etcd-*.db -w table
```

**成功标志**：表里 `TOTAL KEY` 非 0（本环境约 1~2 万），`HASH` 不是全 0。

### 第 2 步：所有 PostgreSQL 库

本环境有 6 个 PG：`harbor`、`keycloak`、`sonar`、`artifactory`、`openproject`、`gitlab`（RPM 自带）。

```bash
for ns_db in "harbor:harbor-database-0:harbor" \
             "keycloak:keycloak-db-0:keycloak" \
             "sonar:sonar-db-0:sonarqube" \
             "artifactory:artifactory-db-0:artifactory" \
             "openproject:openproject-db-0:openproject"; do
  IFS=':' read ns pod db <<< "$ns_db"
  kubectl -n $ns exec $pod -- pg_dump -U $db -Fc $db > /backup/$ns-$(date +%F).dump
done
ls -lh /backup/*.dump
```

**成功标志**：每个 dump 都 > 1MB（Harbor 的约几十 MB），没有 0 字节。

GitLab 单独做（RPM 安装，不在 K8s）：

```bash
gitlab-backup create SKIP=registry,artifacts
ls -lh /var/opt/gitlab/backups/ | tail -3
```

**成功标志**：生成 `*_gitlab_backup.tar`，体积几十 MB 以上。

### 第 3 步：应用目录

```bash
tar czf /backup/jenkins-home-$(date +%F).tgz \
  -C /data/jenkins --exclude=workspace --exclude='jobs/*/builds/*/log' .
tar czf /backup/openproject-assets-$(date +%F).tgz -C /data/openproject/assets .
ls -lh /backup/jenkins-home-*.tgz /backup/openproject-assets-*.tgz
```

**成功标志**：Jenkins 包 > 50MB，OpenProject 包按附件量而定。

### 第 4 步：卷快照（ES / Jaeger / Harbor registry）

浏览器打开 `https://longhorn.corp.local`（`admin` / 见 `.env` 的 `LONGHORN_*`），**Volume → 选中卷 → Snapshot → Create**，给卷名 + 日期。

需要打快照的卷：

| 卷 | 产品 | 为什么必须 |
|---|---|---|
| `data-elasticsearch-0` | ELK | 没有 snapshot 仓库，只能卷级备份 |
| `jaeger-badger` | Jaeger | Badger 无逻辑备份能力 |
| `harbor-registry` | Harbor | 镜像层数据，丢了要重推所有镜像 |

### 第 5 步：记账

```bash
cd /backup && ls -lh *.db *.dump *.tgz > /backup/INDEX-$(date +%F).txt && cat /backup/INDEX-$(date +%F).txt
```

**成功标志**：清单里能看到本轮全部文件。下次恢复时对照这份清单确认「备份齐了没」。

## 3. 日常任务

### 任务 A：只备份一个产品（改配置前）

```bash
# 例：改 Harbor 配置前，只备 Harbor
kubectl -n harbor exec harbor-database-0 -- pg_dump -U harbor -Fc harbor > /backup/harbor-before-$(date +%F-%H%M).dump
```

**什么时候用**：任何 `kubectl edit` / `helm upgrade` 之前的自保动作。

### 任务 B：恢复一个 PostgreSQL 库

```bash
# 例：恢复 OpenProject
kubectl -n openproject scale deploy/openproject-web deploy/openproject-worker deploy/openproject-cron --replicas=0
kubectl -n openproject exec openproject-db-0 -- dropdb -U openproject openproject
kubectl -n openproject exec openproject-db-0 -- createdb -U openproject -O openproject openproject
kubectl -n openproject cp /backup/openproject-<日期>.dump openproject-db-0:/tmp/r.dump
kubectl -n openproject exec openproject-db-0 -- pg_restore -U openproject -d openproject --no-owner /tmp/r.dump
kubectl -n openproject scale deploy/openproject-web --replicas=1
```

**成功标志**：应用起来后能登录、能看到恢复点之前的数据。

### 任务 C：从 Jenkins 备份里捞一个 job

```bash
mkdir -p /tmp/jh && tar xzf /backup/jenkins-home-<日期>.tgz -C /tmp/jh jobs/<job名>
cp -a /tmp/jh/jobs/<job名> /data/jenkins/jobs/
kubectl -n jenkins rollout restart deploy/jenkins
```

**什么时候用**：误删 job / job 配置被改坏。

### 任务 D：查备份占了多少空间、该删哪些

```bash
du -sh /backup/* | sort -h | tail -10
find /backup -name '*.tgz' -mtime +30 -ls     # 30 天前的
```

**规则**：保留最近 7 天每日 + 每月 1 号各一份，其余可删。删之前确认最新一份能 `tar tzf` / `pg_restore -l` 读出来。

### 任务 E：验证备份真的能恢复（每季度一次）

不用真恢复生产库，做「可读性验证」即可：

```bash
ETCDCTL_API=3 etcdctl snapshot status /backup/etcd-最新.db -w table     # 能读出 key 数
pg_restore -l /backup/openproject-最新.dump | head -5                    # 能列出 TOC
tar tzf /backup/jenkins-home-最新.tgz | head -5                          # 能列文件
```

**成功标志**：三条都能输出内容。任一条报错，说明这份备份已经废了，立即重做。

## 4. 权限与角色

| 谁 | 能做什么 |
|---|---|
| root（唯一） | 全部 |
| 其他用户 | 无。`/backup` 权限 700，只有 root 可读 |

**恢复操作必须双人确认**：一个人念命令，一个人看屏幕。原因：`dropdb` 打错库名就把生产库删了，而这是不可逆的。

## 5. 三条红线

1. **不要在业务高峰做 `tar` 备份**。Jenkins home 打包期间 IO 打满，流水线会变慢甚至超时。选没有构建的窗口。
2. **不要用 `cp` 复制正在写的数据库目录**。PG 的数据文件必须走 `pg_dump`，直接 `cp` 拿到的是崩溃不一致状态，恢复后大概率起不来。
3. **不要在没验证的情况下删旧备份**。`ls` 看到文件存在不等于能恢复，先跑任务 E 的三条验证。

## 6. 我卡住了去哪查

| 卡在哪 | 去哪 |
|---|---|
| 不知道某个产品的备份命令 | 该产品 `05-rollback/` 文档的第 2 节「回退前快照」 |
| 恢复后起不来 | 该产品 `06-runbook/` 的排障树；或本文 §7 |
| 磁盘满了 | [`../storage/06-runbook/磁盘容量治理.md`](../../storage/06-runbook/磁盘容量治理.md) |
| 想知道为什么这么设计、还缺什么 | [`08-design/全栈备份与恢复方案.md`](../08-design/全栈备份与恢复方案.md) |
