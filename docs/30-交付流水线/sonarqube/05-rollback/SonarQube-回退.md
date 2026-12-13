---
title: SonarQube 回退
service: sonarqube
type: rollback
env: [all]
version: 10.7-community
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/sonar/
  - scripts/sonar-jfrog/
---

# SonarQube 回退

> 本环境 SonarQube：`sonar` 命名空间，`sonarqube:10.7-community` + 独立 `postgres:16`，
> 三块存储：`sonar-data`（10Gi，ES 索引与数据）、`sonar-plugins`（1Gi）、`sonar-pg`（5Gi，PostgreSQL）。
>
> **官方立场很明确：SonarQube 不支持降级。** 升级时执行的 DB migration 单向，内置 Elasticsearch 索引与版本强绑定。
> 所以本文的"回退"= **升级前备份 + 整体恢复到备份点**，不是版本回退。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 数据影响 |
|---|---|---|---|
| 新版本起不来 / 启动报 DB migration 失败 | 3.1 镜像回退（仅当 DB 未迁移完） | 5 min | 无 |
| 升级成功但扫描结果异常、规则丢失 | 3.2 全量恢复（DB + data + plugins） | 30 min | 回退点之后的分析记录全丢 |
| 新装插件导致启动失败 | 3.3 只回 `sonar-plugins` | 5 min | 无 |
| 已升级到新大版本、想退回 10.7 | **不可行**，见第 5 节 | — | — |

**判断依据**：看 web 日志有没有跑过 `Database migration` / `Schema migration`。
跑之前可以纯镜像回退；跑完之后只能整体恢复。

## 2. 回退前快照

**每次升级/装插件前必须做，缺一不可：**

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /root/backup/sonar-$TS

# 1) 停应用，避免 ES 与 PG 写入
kubectl -n sonar scale deploy/sonarqube --replicas=0
kubectl -n sonar wait --for=delete pod -l app=sonarqube --timeout=180s

# 2) 逻辑备份数据库（PG 可以不停，但停应用更干净）
kubectl -n sonar exec deploy/sonar-db -- \
  pg_dump -U sonar -d sonar -Fc -f /tmp/sonar-$TS.dump
kubectl -n sonar cp sonar-db-<pod>:/tmp/sonar-$TS.dump /root/backup/sonar-$TS/
ls -lh /root/backup/sonar-$TS/sonar-$TS.dump

# 3) 物理备份数据与插件目录
tar czf /root/backup/sonar-$TS/sonar-data.tgz    -C /data sonar
tar czf /root/backup/sonar-$TS/sonar-plugins.tgz -C /data sonar-plugins
tar tzf /root/backup/sonar-$TS/sonar-data.tgz | head -3

# 4) 记录当前镜像与插件清单
kubectl -n sonar get deploy sonarqube \
  -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
ls /data/sonar-plugins/*.jar | xargs -n1 basename > /root/backup/sonar-$TS/plugins.txt

# 5) 恢复服务
kubectl -n sonar scale deploy/sonarqube --replicas=1
kubectl -n sonar rollout status deploy/sonarqube --timeout=600s
```

判据：dump 文件非 0 且 > 1 MB；`plugins.txt` 条数与 `/data/sonar-plugins` 一致。

## 3. 回退步骤

### 3.1 应用层回退（DB 尚未迁移时可用）

```bash
# 先看日志确认没跑过 migration
kubectl -n sonar logs deploy/sonarqube --previous --tail=200 | grep -i 'migration' || echo 'no migration found'

kubectl -n sonar set image deploy/sonarqube \
  sonarqube=192.168.200.12:30090/library/sonarqube:10.7-community

kubectl -n sonar rollout status deploy/sonarqube --timeout=600s
```

若日志里已出现 `Database migration done` 或 `Schema migration`，跳到 3.2——只回镜像会得到
`The database was previously migrated by a newer version` 直接退出。

### 3.2 数据层回退（全量恢复到备份点）

```bash
TS=<备份时间戳>
kubectl -n sonar scale deploy/sonarqube --replicas=0
kubectl -n sonar wait --for=delete pod -l app=sonarqube --timeout=180s

# --- 1) 恢复 PostgreSQL ---
kubectl -n sonar exec -i deploy/sonar-db -- \
  pg_restore -U sonar -d sonar --clean --if-exists --no-owner < /root/backup/sonar-$TS/sonar-$TS.dump

# --- 2) 恢复 sonar-data（ES 索引 + 配置） ---
mv /data/sonar /data/sonar.broken-$(date +%s)
tar xzf /root/backup/sonar-$TS/sonar-data.tgz -C /data
chown -R 1000:1000 /data/sonar

# --- 3) 恢复 plugins ---
rm -rf /data/sonar-plugins
tar xzf /root/backup/sonar-$TS/sonar-plugins.tgz -C /data
chown -R 1000:1000 /data/sonar-plugins

# --- 4) 用备份点对应版本启动 ---
kubectl -n sonar set image deploy/sonarqube \
  sonarqube=192.168.200.12:30090/library/sonarqube:10.7-community
kubectl -n sonar scale deploy/sonarqube --replicas=1
kubectl -n sonar rollout status deploy/sonarqube --timeout=900s
```

判据：日志出现 `SonarQube is operational`；`/api/system/status` 的 `status` 为 `UP`。

> 恢复顺序不能换：**必须先 PG 后 ES**。ES 索引里存着指向 DB 的 id，先起 ES 再换 DB 会触发全量重建，
> 小环境重建 20 分钟起，且分析历史可能对不上。

### 3.3 配置/插件回退

```bash
# 只回插件（新版插件与旧 SQ 不兼容时）
kubectl -n sonar scale deploy/sonarqube --replicas=0
rm -rf /data/sonar-plugins/*
tar xzf /root/backup/sonar-$TS/sonar-plugins.tgz -C /data --strip-components=1
chown -R 1000:1000 /data/sonar-plugins
kubectl -n sonar scale deploy/sonarqube --replicas=1
```

SonarQube 的核心配置（质量门禁、规则、项目）都在 DB 里，K8s 侧只有 Deployment/Service/Secret，
改错就 `git revert` + `kubectl apply -f manifests/sonar/`。

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| Pod 就绪 | `kubectl -n sonar get pod,pvc` | web/db 均 Running，3 个 PVC Bound |
| 系统状态 | `curl -s -u $SONAR_TOKEN: http://sonar.corp.local/api/system/status` | `"status":"UP"` |
| 版本 | `curl -s .../api/server/version` | 与备份点版本一致 |
| 后台任务 | `curl -s .../api/ce/component` | 无 failing 任务堆积 |
| 项目数 | `curl -s .../api/projects/search?ps=1` 的 `paging.total` | 与备份前一致 |
| 质量门禁 | 项目页 → Quality Gate | 规则与阈值正常 |
| 扫描可用 | 触发一次 `maven-demo` 的 sonar 扫描 | 分析成功、报告可看 |
| 插件加载 | 日志中 `Plugin cache` / `Loaded plugins` | 无 `failed to load` |

## 5. 不可逆点（必读）

1. **DB migration 单向。** 升级时 Liquibase 把 schema 推到新版本，旧版 SonarQube 启动会拒绝并退出。这是官方设计，没有开关。
2. **内置 Elasticsearch 索引与版本绑定。** 换版本后索引目录不兼容，SonarQube 会删索引重建——重建不丢 DB 数据，但期间所有搜索/页面报错。
3. **分析历史无法单独回退。** 它存在 PG 里，只能随 3.2 整体回到备份点。
4. **插件版本强绑定 SQ 版本。** 10.7 的插件 jar 不能拿到 10.8 用，反之亦然。回退时 `sonar-plugins` 必须与镜像同批。

## 6. 回退后必须做的事

- 在 `../02-install/Sonar与Artifactory.md` 补「回退记录」：备份点时间、恢复耗时、丢失的分析范围
- 通知研发：回退点之后提交的扫描结果需重新触发
- 检查 Jenkins 共享库里的 `SONAR_TOKEN` 是否仍有效（回退会恢复旧 DB，token 以旧库为准）
- 把「升级前必做 2 节备份」写进该文档的升级检查清单，缺一项就不许升级
