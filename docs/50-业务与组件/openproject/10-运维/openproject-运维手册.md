---
title: OpenProject 运维手册
service: openproject
type: ops
env: [dev, test, prod]
version: 15-slim
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/openproject/
---

# OpenProject 运维手册

> 项目管理系统，四个部件：`web`（Puma）、`worker`（后台任务）、`cron`（定时任务）、`PG16` + `memcached`。**worker 挂了页面还能开，但邮件、导出、定时任务全停**——这是最容易漏检的一点。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| web/worker/cron 三个 Deployment、PG、memcached | 项目数据内容 |
| 附件存储（PVC） | 用户与组（OpenLDAP + Keycloak） |
| 邮件出站配置 | 业务工作流配置 |
| 备份与升级 | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | 四个部件 | `kubectl -n openproject get pod` | web 1/1、worker 1/1、cron 1/1、db 1/1、memcached 1/1 | worker 挂了最容易被忽略 |
| 2 | 页面 | `curl -sk -o /dev/null -w '%{http_code}' https://openproject.corp.local/` | 302（跳登录） | 502 = web 挂了 |
| 3 | 健康接口 | `curl -s http://openproject-web:8080/health_checks/default` | 200 | 500 = DB 或 memcached 不通 |
| 4 | worker 队列 | `kubectl -n openproject logs deploy/openproject-worker --tail=50` | 无 `error` / 任务在跑 | 有堆积看 Sidekiq 队列 |
| 5 | cron | `kubectl -n openproject logs deploy/openproject-cron --tail=20` | 有定时任务日志 | 无输出 = 没在跑 |
| 6 | 附件盘 | `kubectl -n openproject exec deploy/openproject-web -- df -h /var/openproject/assets` | < 80% | 附件占满会导致上传失败 |

## 3. 组件职责

| 组件 | 作用 | 挂了什么症状 |
| --- | --- | --- |
| `openproject-web` | Puma，处理 HTTP | 页面打不开 |
| `openproject-worker` | Sidekiq，异步任务（邮件、导出、webhook） | 页面正常但操作"没反应" |
| `openproject-cron` | 定时任务（提醒、汇总） | 收不到定时邮件 |
| `openproject-db`（PG16） | 数据 | 全站 500 |
| `memcached` | 缓存 | 变慢，偶发 500 |

## 4. 常用操作

```bash
# 进 rails console（改配置前先备份）
kubectl -n openproject exec -it deploy/openproject-web -- \
  bundle exec rails console

# 清缓存
kubectl -n openproject rollout restart deploy/openproject-web

# 手工触发一次 worker 任务（示例：清临时文件）
kubectl -n openproject exec deploy/openproject-worker -- \
  bundle exec rake tmp:cache:clear

# 数据库迁移（升级后必须做）
kubectl -n openproject exec deploy/openproject-web -- \
  bundle exec rake db:migrate
```

## 5. 备份

```bash
# 1) 数据库
kubectl -n openproject exec openproject-db-0 -- \
  pg_dump -U openproject openproject | gzip > /data/backups/openproject-$(date +%F).sql.gz

# 2) 附件与配置（PVC）
kubectl -n openproject exec deploy/openproject-web -- \
  tar czf - /var/openproject/assets > /data/backups/openproject-assets-$(date +%F).tar.gz

# 3) 校验
gzip -t /data/backups/openproject-*.sql.gz
```

**恢复顺序**：先起 PG → 导入 dump → 恢复 assets → 起 web/worker。

## 6. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| web | `kubectl -n openproject logs deploy/openproject-web --tail=100` |
| worker | `kubectl -n openproject logs deploy/openproject-worker --tail=100` |
| cron | `kubectl -n openproject logs deploy/openproject-cron --tail=50` |
| 审计 | 管理台 → Administration → 信息 |
| 指标 | 无原生 exporter，靠 blackbox 探首页 |

## 7. 容量与水位

| 项 | 当前 | 阈值 |
| --- | --- | --- |
| 内存 | 约 1.3 GiB（web 为主） | — |
| 附件盘 | PVC | 80% |
| 数据库 | PG16 小库 | — |
| worker 并发 | 默认 | 任务积压时调 |

## 8. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每日 | §2 前 5 项 |
| 每周 | 看 worker 有无失败任务；看附件盘增长 |
| 每月 | 备份 DB + assets；清临时文件 |
| 每季 | 升级（见 `04-升级/`）；复核邮件配置 |

## 9. 变更与回退

- 改环境变量：改 Deployment → 滚动重启（web 与 worker **都要重启**，否则配置不一致）
- 升级：拉新镜像 → `db:migrate` → 重启（迁移不可逆，必须先备份）
- 回退：见 `05-回退/OpenProject-回退.md`

## 10. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 页面 500 | `logs deploy/openproject-web` | DB 连不上 / memcached 挂了 |
| 操作没反应（不报错） | `logs deploy/openproject-worker` | worker 挂了或队列堵 |
| 收不到通知邮件 | 看 worker + SMTP 配置 | worker 挂 / SMTP 配置错 |
| 上传附件失败 | `df -h /var/openproject/assets` | 盘满 |
| 升级后报 schema 错 | 是否跑了 `db:migrate` | 漏迁移 |