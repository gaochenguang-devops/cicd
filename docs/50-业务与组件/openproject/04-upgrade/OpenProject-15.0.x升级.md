---
title: OpenProject 15.0.x 线内升级
service: openproject
type: upgrade
env: [dev, test, prod]
version: 15
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/openproject/
---

# OpenProject 升级到 15.0.x

> 覆盖 **15 同一条线内的 patch / minor 升级**（15.0 → 15.1 → 15.x）。
> **跨大版本（15 → 16）不要用本文**：16 会带不可逆 schema 变更与 Ruby/Rails 大版本跳变，必须单独排期并做完整恢复演练。
> OpenProject 的升级本质是「一次数据库迁移 + 一次资产重编译」，镜像版本只是外壳。

## 1. 升级概览

| 项 | 当前（2026-12-13 实测） | 目标 |
|---|---|---|
| web | `openproject/openproject:15-slim`，Deployment 1 副本 | `15.<patch>-slim` |
| worker | 同镜像，Deployment 1 副本（后台任务：邮件、导出、备份） | **必须与 web 同 tag** |
| cron | 同镜像，Deployment 1 副本（定时任务：提醒、清理） | **必须与 web 同 tag** |
| 数据库 | `postgres:16`，StatefulSet，PVC `openproject-pg` 5Gi | 不动（15.x 不要求升 PG） |
| 缓存 | `memcached:1.6-alpine` | 不动 |
| 资产卷 | PVC `openproject-assets` 4Gi，`local` SC，**属主必须 999** | 迁移时会重写 |
| 入口 | `https://openproject.corp.local`（经 gateway，Keycloak OIDC） | 不变 |
| 停机窗口 | — | **15~30 分钟**（取决于 migration 时长），web 全程不可用 |

**为什么必须停机**：`db:migrate` 期间数据库 schema 处于中间态，旧代码读新表会直接 500。OpenProject 官方明确要求维护窗口，不支持在线迁移。

## 2. 破坏性变更（必读）

1. **`db:migrate` 没有可靠的 down。**
   Rails migration 的 `down` 方法在 OpenProject 里大量标记为 `raise ActiveRecord::IrreversibleMigration`。所以升级失败**只能恢复 PG 备份**，不存在「migrate 回滚」。这是整个流程里唯一的硬约束——§3 的 `pg_dump` 不是可选项。

2. **web / worker / cron 三个 Deployment 必须同 tag。**
   只升 web 不升 worker，会出现「web 写入新格式附件元数据、worker 读不懂」的静默失败（导出任务卡在 `queued` 不动，日志无报错）。三个一起 `set image`。

3. **assets 卷属主必须是 999，migration Job 会改它。**
   `openproject-assets` 是 `local` StorageClass 的 hostPath 卷，初始属主由 §4 之前的手工 `chown 999:999` 设定。如果 migration 用 root 跑（`securityContext` 没设 `runAsUser`），卷里会混入 root 属主文件，之后 web 以 999 启动时读不了 CSS/JS → 页面无样式、Kibana 式白屏。§4.4 有强制修正命令。

4. **15.x 内 patch 不改 schema 形状**，多数是安全修复和 bugfix；但 **minor（15.0 → 15.1）一定带 migration**，必须走完整流程，不能只换镜像。

5. **Keycloak OIDC 的 `redirect_uri` 不变**，升级不需要动 Keycloak。但如果升级后登录报 `invalid_redirect_uri`，检查 `OPENPROJECT_HOST__NAME` 环境变量是否在升级中被覆盖（它决定回调地址）。

## 3. 前置检查

```bash
# 0. 现状快照
kubectl -n openproject get deploy,sts,pvc -o wide
for d in openproject-web openproject-worker openproject-cron; do
  echo -n "$d: "; kubectl -n openproject get deploy $d -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
done
# 判据：三个 tag 完全一致，否则先纠正再升级

# 1. 应用健康
curl -sk https://openproject.corp.local/health_checks/all | jq .
# 判据：所有项 "status": "OK"

# 2. 数据库备份（必须，且必须验证能读）
kubectl -n openproject exec openproject-db-0 -- \
  pg_dump -U openproject -Fc openproject > /backup/openproject-$(date +%F-%H%M).dump
ls -lh /backup/openproject-*.dump
pg_restore -l /backup/openproject-*.dump | head -5     # 判据：能列出 TOC，不是空文件

# 3. 当前 migration 版本（升级后对照）
kubectl -n openproject exec deploy/openproject-web -- \
  bundle exec rails runner 'puts ActiveRecord::Migrator.current_version'
# 记下这个数字，§5 验证时要比它大

# 4. 附件量（估算 assets 卷空间，4Gi 够不够）
kubectl -n openproject exec deploy/openproject-web -- du -sh /var/openproject/assets
# 判据：< 3Gi，否则先扩容卷再升级

# 5. 后台队列清空（避免 worker 在迁移中被 kill 留下半成品）
curl -sk -u ${OPENPROJECT_API_TOKEN}: https://openproject.corp.local/api/v3/job_statuses | head -40
# 判据：没有 status 为 "in_queue" / "in_process" 的任务
```

判据汇总：

| 检查 | 通过标准 |
|---|---|
| 三镜像一致 | web = worker = cron |
| 健康检查 | `/health_checks/all` 全 OK |
| PG 备份 | dump 文件 >1MB，`pg_restore -l` 能列出 TOC |
| migration 版本 | 拿到具体数字（15.x 常态是 2024xxxx 这类时间戳） |
| 资产空间 | 已用 < 卷容量 75% |
| 队列 | 无 in_queue / in_process |

## 4. 升级步骤

### 4.1 停 cron 与 worker（保留 web 供公告）

```bash
kubectl -n openproject scale deploy/openproject-cron --replicas=0
kubectl -n openproject scale deploy/openproject-worker --replicas=0
```

### 4.2 停 web（进入维护窗口）

```bash
kubectl -n openproject scale deploy/openproject-web --replicas=0
kubectl -n openproject get pods    # 判据：只剩 openproject-db-0 与 memcached
```

### 4.3 用一次性 Job 跑迁移

最稳的做法是**用新镜像跑 migration**，而不是先进新版本 Pod 再 exec（后者如果 migration 失败，Pod 会 CrashLoop 反复重试 migration，把库改成半成品）。

```bash
cat <<'EOF' | kubectl -n openproject apply -f -
apiVersion: batch/v1
kind: Job
metadata:
  name: openproject-migrate-15x
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      securityContext:
        runAsUser: 999
        runAsGroup: 999
        fsGroup: 999
      containers:
      - name: migrate
        image: openproject/openproject:15.<patch>-slim
        command: ["bash","-lc"]
        args:
          - |
            set -e
            echo "== db:migrate =="
            bundle exec rake db:migrate
            echo "== assets:precompile =="
            bundle exec rake assets:precompile
            echo "== cache:clear =="
            bundle exec rake cache:clear
            echo "== done =="
        envFrom:
        - secretRef: { name: openproject-secrets }
        - configMapRef: { name: openproject-config }
        volumeMounts:
        - { name: assets, mountPath: /var/openproject/assets }
      volumes:
      - name: assets
        persistentVolumeClaim: { claimName: openproject-assets }
EOF

kubectl -n openproject logs -f job/openproject-migrate-15x
kubectl -n openproject wait --for=condition=complete job/openproject-migrate-15x --timeout=1800s
```

预期输出尾部：`== done ==`，Job 状态 `Complete`。

**任一步报错就停手**，不要 `kubectl delete job` 后重试——先看具体 migration 名，判断是「环境问题」还是「schema 冲突」。前者修完可重跑（migration 是幂等的，已执行的会跳过）；后者直接进 §6 回退。

### 4.4 修正资产卷属主（容易漏）

```bash
kubectl -n openproject run assets-fix --rm -it --restart=Never \
  --image=openproject/openproject:15.<patch>-slim \
  --overrides='{"spec":{"securityContext":{"runAsUser":0}}}' \
  -- chown -R 999:999 /var/openproject/assets --from-claim=openproject-assets 2>/dev/null || \
kubectl -n openproject exec openproject-db-0 -- echo "跳过（见下方说明）"
```

这条命令在不同 kubectl 版本上参数不一致，**更可靠的做法**是在宿主机上直接改：

```bash
ssh root@192.168.200.12 'find /data/openproject/assets -not -user 999 -exec chown 999:999 {} + ; ls -ld /data/openproject/assets'
# 判据：输出里 uid=999，且没有 "Operation not permitted"
```

（`openproject-assets` 是 `local` SC 的 hostPath，宿主机路径以 `kubectl -n openproject get pv -o yaml | grep path` 为准。）

### 4.5 起 web / worker / cron（同一新 tag）

```bash
for d in openproject-web openproject-worker openproject-cron; do
  kubectl -n openproject set image deploy/$d openproject=openproject/openproject:15.<patch>-slim
done
kubectl -n openproject scale deploy/openproject-web --replicas=1
kubectl -n openproject rollout status deploy/openproject-web --timeout=600s
kubectl -n openproject scale deploy/openproject-worker --replicas=1
kubectl -n openproject scale deploy/openproject-cron --replicas=1
kubectl -n openproject rollout status deploy/openproject-worker deploy/openproject-cron --timeout=300s
```

预期 web 日志含 `Listening on http://0.0.0.0:8080` 且无 `PG::UndefinedColumn`。

### 4.6 清理迁移 Job

```bash
kubectl -n openproject delete job openproject-migrate-15x
```

## 5. 升级后验证

| 检查项 | 命令 | 期望 | 实测 |
|---|---|---|---|
| 健康检查 | `curl -sk https://openproject.corp.local/health_checks/all` | 全 OK | |
| migration 版本 | `bundle exec rails runner 'puts ActiveRecord::Migrator.current_version'` | 比 §3 记录的**大** | |
| 登录 | 浏览器走 Keycloak SSO | 能进，不报 `invalid_redirect_uri` | |
| 样式 | 打开任意工作包页 | CSS/JS 正常加载，不是白屏/裸 HTML | |
| 三镜像一致 | `kubectl -n openproject get deploy -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.template.spec.containers[0].image}{"\n"}{end}'` | 三个 tag 相同 | |
| 附件下载 | 找一个带附件的工单，点下载 | 返回文件，不是 500 | |
| 后台任务 | 触发一次「导出 CSV」 | `job_statuses` 里状态从 in_queue → success | |
| 邮件 | 触发一次「忘记密码」 | worker 日志有 SMTP 发送记录，不报 `Connection refused` | |

## 6. 回退触发条件

出现以下任一情况，**立即回退**：

- migration Job 失败且错误是 `PG::DuplicateTable` / `PG::UndefinedColumn` / `ActiveRecord::IrreversibleMigration`
- web 起来后 `/health_checks/all` 有非 OK 项，或日志持续 `PG::UndefinedColumn`
- 登录后 500，且日志指向 `Keycloak`/`omniauth` 配置
- 30 分钟内后台任务 100% 卡在 `in_queue`

回退**必须走数据层**，镜像回退不够：

```bash
# 1. 全停
kubectl -n openproject scale deploy/openproject-web deploy/openproject-worker deploy/openproject-cron --replicas=0

# 2. 恢复 PG（先 drop 再 restore，避免残留新表）
kubectl -n openproject exec openproject-db-0 -- dropdb -U openproject openproject
kubectl -n openproject exec openproject-db-0 -- createdb -U openproject -O openproject openproject
kubectl -n openproject cp /backup/openproject-<时间>.dump openproject-db-0:/tmp/restore.dump
kubectl -n openproject exec openproject-db-0 -- pg_restore -U openproject -d openproject --no-owner /tmp/restore.dump

# 3. 镜像退回旧 tag + 恢复资产属主
kubectl -n openproject set image deploy/openproject-web openproject=openproject/openproject:15-slim
kubectl -n openproject set image deploy/openproject-worker openproject=openproject/openproject:15-slim
kubectl -n openproject set image deploy/openproject-cron openproject=openproject/openproject:15-slim
ssh root@192.168.200.12 'chown -R 999:999 /data/openproject/assets'

# 4. 起服务
kubectl -n openproject scale deploy/openproject-web --replicas=1
kubectl -n openproject rollout status deploy/openproject-web --timeout=600s
kubectl -n openproject scale deploy/openproject-worker deploy/openproject-cron --replicas=1
```

**恢复 PG 会丢失备份点之后的全部业务数据**（工单、评论、附件元数据）。这是 OpenProject 升级唯一真正的代价，所以 §3 的备份必须在停服后、迁移前立刻做。

完整清单见 [`../05-rollback/OpenProject-回退.md`](../05-rollback/OpenProject-回退.md)。

## 7. 实测记录

| 项 | 值 |
|---|---|
| 执行时间 | 未执行（15.x 线升级预案，基线 2026-12-13 采集） |
| 停机时长 | 预期 15~30 分钟（migration 是主要耗时） |
| 升级前版本 / digest | `openproject/openproject:15-slim`（web/worker/cron 三处一致） |
| 升级后版本 / digest | 执行时回填 |
| 遗留问题 | `db:migrate` 不可逆，回退成本 = 丢数据；assets 属主 999 是易漏点，已单列 §4.4 |

**执行后必须回填本表。**
