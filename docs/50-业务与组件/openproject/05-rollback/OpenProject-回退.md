---
title: OpenProject 回退
service: openproject
type: rollback
env: [all]
version: 15-slim
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/openproject/
  - scripts/openproject/
---

# OpenProject 回退

> 本环境 OpenProject：`openproject` 命名空间，四个工作负载
> （`openproject-web` / `openproject-worker` / `openproject-cron` / `openproject-db`）+ `openproject-cache`（memcached）。
> 镜像 `openproject:15-slim` + `postgres:16`，存储 `openproject-pg`（5Gi）与 `openproject-assets`（4Gi），
> 均为 `local` StorageClass（宿主机目录，属主必须是 999）。
>
> **关键约束：升级时会跑 `rake db:migrate`，Rails migration 单向。**
> 迁移跑过之后，旧版本镜像启动会直接报 schema 版本不符。回退 = 恢复数据库备份，不是换镜像。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 数据影响 |
|---|---|---|---|
| 新版本起不来、seed Job 失败（未 migrate） | 3.1 镜像回退 | 5 min | 无 |
| 升级完成但功能异常（已 migrate） | 3.2 恢复 PG + assets + 镜像 | 30 min | 回退点之后的数据全丢 |
| 附件/富文本显示 404 | 3.3 恢复 assets | 10 min | 无 |
| LDAP/Keycloak 集成登录失败 | 3.3 配置回退 | 5 min | 无 |

**先看 seed Job 有没有跑完**：

```bash
kubectl -n openproject get jobs
kubectl -n openproject logs job/openproject-seed --tail=50 | grep -i 'migrat'
```

没 migrate 过 → 走 3.1；已 migrate → 只能走 3.2。

## 2. 回退前快照

**每次升级前必做，且必须在 seed Job 之前做：**

```bash
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p /root/backup/openproject-$TS

# 1) 停写：web/worker/cron 全停，DB 保留
kubectl -n openproject scale deploy/openproject-web    --replicas=0
kubectl -n openproject scale deploy/openproject-worker --replicas=0
kubectl -n openproject scale deploy/openproject-cron   --replicas=0

# 2) 数据库逻辑备份
kubectl -n openproject exec deploy/openproject-db -- \
  pg_dump -U openproject -d openproject -Fc -f /tmp/op-$TS.dump
kubectl -n openproject cp $(kubectl -n openproject get pod -l app=openproject-db -o jsonpath='{.items[0].metadata.name}'):/tmp/op-$TS.dump \
  /root/backup/openproject-$TS/
ls -lh /root/backup/openproject-$TS/op-$TS.dump

# 3) 附件目录（宿主机上直接打包，PV 是 local）
tar czf /root/backup/openproject-$TS/assets.tgz -C /data openproject-assets
tar tzf /root/backup/openproject-$TS/assets.tgz | head -3

# 4) 镜像与环境变量快照
kubectl -n openproject get deploy,cm,secret -o yaml > /root/backup/openproject-$TS/manifests.yaml
kubectl -n openproject get deploy \
  -o custom-columns='NAME:.metadata.name,IMG:.spec.template.spec.containers[0].image' --no-headers \
  > /root/backup/openproject-$TS/images.txt

# 5) 恢复服务
kubectl -n openproject scale deploy/openproject-web    --replicas=1
kubectl -n openproject scale deploy/openproject-worker --replicas=1
kubectl -n openproject scale deploy/openproject-cron   --replicas=1
```

判据：dump > 10 MB（空库也有几 MB），assets 包能列出 `openproject-assets/` 下按项目 id 分目录的结构。

## 3. 回退步骤

### 3.1 应用层回退（未 migrate 时）

```bash
# 确认迁移状态
kubectl -n openproject exec deploy/openproject-web -- \
  bundle exec rails db:version 2>/dev/null || true

kubectl -n openproject rollout undo deploy/openproject-web
kubectl -n openproject rollout undo deploy/openproject-worker
kubectl -n openproject rollout undo deploy/openproject-cron

kubectl -n openproject rollout status deploy/openproject-web --timeout=600s
kubectl -n openproject rollout status deploy/openproject-worker --timeout=600s
```

或显式指定旧 tag：

```bash
for d in openproject-web openproject-worker openproject-cron; do
  kubectl -n openproject set image deploy/$d \
    openproject=harbor.corp.local/library/openproject:15-slim
done
```

> 三个组件必须**同版本**。web 用 15、worker 用 14 会导致后台任务反序列化失败。

### 3.2 数据层回退（已 migrate 后唯一路径）

顺序不能乱：**停 → 回 PG → 回 assets → 回镜像 → 起**。

```bash
TS=<备份时间戳>

# 1) 全停
kubectl -n openproject scale deploy/openproject-web    --replicas=0
kubectl -n openproject scale deploy/openproject-worker --replicas=0
kubectl -n openproject scale deploy/openproject-cron   --replicas=0

# 2) 恢复数据库
kubectl -n openproject exec -i deploy/openproject-db -- \
  pg_restore -U openproject -d openproject --clean --if-exists --no-owner \
  < /root/backup/openproject-$TS/op-$TS.dump

# 3) 恢复附件
mv /data/openproject-assets /data/openproject-assets.broken-$(date +%s)
tar xzf /root/backup/openproject-$TS/assets.tgz -C /data
chown -R 999:999 /data/openproject-assets

# 4) 回镜像
for d in openproject-web openproject-worker openproject-cron; do
  kubectl -n openproject set image deploy/$d \
    openproject=harbor.corp.local/library/openproject:15-slim
done

# 5) 起（web 先起，worker/cron 后起）
kubectl -n openproject scale deploy/openproject-web --replicas=1
kubectl -n openproject rollout status deploy/openproject-web --timeout=600s
kubectl -n openproject scale deploy/openproject-worker --replicas=1
kubectl -n openproject scale deploy/openproject-cron   --replicas=1
```

判据：web 日志出现 `Listening on http://0.0.0.0:8080`，且 `db:version` 与备份点一致。

> 恢复后如果报 `PG::UndefinedTable`，说明 dump 恢复不完整（通常是在 web 还在写的时候恢复的）。
> 重来一次，确保三个业务组件副本数为 0。

### 3.3 配置回退

```bash
cd /root/cicd && git log --oneline -5 -- manifests/openproject/
git checkout <上个好提交> -- manifests/openproject/
kubectl -n openproject apply -f manifests/openproject/

kubectl -n openproject rollout restart deploy/openproject-web
kubectl -n openproject rollout restart deploy/openproject-worker
```

配置相关注意点：

- **LDAP / OIDC 参数**在 Secret 里，回退配置不会自动回退 Secret，需一起 `kubectl apply`
- `OPENPROJECT_HOST__NAME`、`OPENPROJECT_HTTPS` 等环境变量改错会导致登录后跳转死循环
- memcached 里的 session 可以清：`kubectl -n openproject rollout restart deploy/openproject-cache`

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| 全部就绪 | `kubectl -n openproject get deploy,pod` | 5 个 Deployment 全 1/1 |
| 健康检查 | `curl -s -o /dev/null -w '%{http_code}' http://openproject.corp.local/health_checks/default` | 200 |
| 版本 | 页面 `/admin/info` | 与回退目标一致 |
| 项目/工单数 | `/api/v3/projects` 与 `/api/v3/work_packages?pageSize=1` 的 total | 与备份前一致 |
| 附件可读 | 打开一个带附件的工单 | 附件能下载 |
| 后台任务 | `/admin/background_jobs` 或 worker 日志 | 队列在消费，无大量 failed |
| 登录 | Keycloak OIDC + LDAP 两种方式 | 都能进，组映射正确 |
| 种子数据 | `kubectl -n openproject get job` | seed Job 状态为 Complete（不要重跑） |

## 5. 不可逆点（必读）

1. **Rails migration 单向。** `openproject-seed` Job 会执行 `db:migrate`，之后旧镜像启动报 `Pending migrations` 或 schema 版本错误。这是 OpenProject 的硬约束。
2. **`local` StorageClass + hostPath，`fsGroup` 不生效。** 恢复 assets 后必须手工 `chown 999:999`，否则 web 起来但附件全部 500。
3. **回退点之后的数据全丢。** 包括工单、评论、附件、用户改动。回退前必须业务签字确认。
4. **seed Job 不能重跑。** 它带初始化逻辑（建管理员、建默认项目），重复执行会报 `already exists` 或产生脏数据；回退后如需迁移，单独跑 `db:migrate` 而不是整个 seed。

## 6. 回退后必须做的事

- 在 `../02-install/OpenProject部署与集成.md` 补「回退记录」：备份点、丢失数据范围、恢复耗时
- 通知使用方：回退点之后的操作需重做
- 检查与 Jenkins / GitLab 的集成 token 是否仍有效（回退会恢复旧 DB，token 以旧库为准）
- 把「升级前必须先跑 2 节备份」写进升级流程，且明确要求 seed Job 在备份之后执行
