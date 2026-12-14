---
title: Nexus 运维手册
service: nexus
type: ops
env: [dev, test]
version: 3
status: active
owner: Morning
updated: 2026-12-14
paths: manifests/nexus/
---

# Nexus 运维手册

> **旧制品库，处于"逐步迁到 Artifactory"的过渡状态**。运维策略是"保活、别扩、随时准备下线"，不是继续建设。

## 1. 运维边界

| 我负责 | 不归我管 |
| --- | --- |
| Nexus 本体、blob store、仓库 | 制品迁移策略（见 `09-对接/`） |
| 存量仓库的只读可用性 | 新项目接入（新项目一律用 Artifactory） |
| 下线前的数据导出 | — |

## 2. 每天 5 分钟巡检

| # | 检查项 | 命令 | 期望 | 异常动作 |
| --- | --- | --- | --- | --- |
| 1 | Pod | `kubectl -n nexus get pod` | `nexus-*` 1/1 | 启动慢，给足 3 分钟 |
| 2 | 状态接口 | `curl -s -o /dev/null -w '%{http_code}' http://nexus.corp.local/service/rest/v1/status` | 200 | 503 = 启动中或 blob store 坏 |
| 3 | 存储 | `kubectl -n nexus exec deploy/nexus -- df -h /nexus-data` | < 80% | 清旧 snapshot |
| 4 | 下载能力 | `curl -s -o /dev/null -w '%{http_code}' http://nexus.corp.local/repository/<repo>/<path>` | 200 | 404 = 制品不在 |
| 5 | blob store | 管理台 → Repository → Blob Stores | 无 `Unavailable` | 存储挂载丢了会 Unavailable |

## 3. 现状与去向

| 项 | 现状 |
| --- | --- |
| 角色 | 旧制品库，保留存量读取 |
| 新项目接入 | **不再接入**，统一走 Artifactory |
| 迁移方式 | 按仓库逐个导出 → 导入 Artifactory（见 `09-对接/nexus-对接.md`） |
| 下线前置 | 确认没有流水线/项目还在拉 Nexus 的依赖 |

**下线前的检查**（重要，别凭感觉删）：

```bash
# 1) 看最近 30 天还有没有访问（管理台 → 监控 → 请求量）
# 2) grep 全仓配置，确认没有仓库地址还指向 nexus
grep -rn "nexus.corp.local" --include=*.xml --include=*.yaml --include=*.yml --include=Jenkinsfile .
grep -rn "nexus.corp.local" ~/.m2/settings.xml 2>/dev/null
# 3) 备份 nexus-data 目录后再停
```

## 4. 清理与容量

```bash
# 看各仓库占用（管理台 → Browse 更直观）
du -sh /data/nexus/*

# 清 snapshot（管理台 → Repository → 清理策略，或脚本调 REST）
curl -u admin:$NEXUS_PASSWORD -X DELETE \
  "http://nexus.corp.local/service/rest/v1/repositories/<repo>/..." 
```

> Nexus 3 的 `compact blob store` 任务能回收已删对象占的空间，跑之前确保没在写。

## 5. 日志与指标

| 对象 | 怎么看 |
| --- | --- |
| 主日志 | `kubectl -n nexus logs deploy/nexus --tail=200` |
| 请求日志 | `.../nexus-data/log/request.log` |
| 指标 | 原生支持 `/service/metrics/prometheus`（需开启） |

## 6. 容量与水位

| 项 | 当前 | 阈值 |
| --- | --- | --- |
| 数据目录 | 未单独统计（`/data/nexus`） | 80% |
| 内存 | 约 1.0 GiB | — |
| 仓库数 | 数个（maven 相关） | 不再新增 |

## 7. 例行维护

| 周期 | 做什么 |
| --- | --- |
| 每周 | 看是否还有访问量（没有就推进下线） |
| 每月 | 备份 `nexus-data`；清 snapshot |
| 每季 | 评估下线：迁移剩余仓库 → 通知 → 观察 2 周 → 停服 |

## 8. 变更与回退

- 不做功能建设，只做保活
- 回退：见 `05-回退/Nexus-回退.md`
- 下线回退：保留 `nexus-data` 备份 3 个月再删

## 9. 值班速查

| 症状 | 第一个命令 | 常见原因 |
| --- | --- | --- |
| 503 | `kubectl -n nexus logs deploy/nexus --tail=50` | 启动中 / blob store 不可写 |
| 依赖拉不到（404） | 管理台 Browse 找路径 | 制品不存在或仓库名错 |
| 磁盘满 | `df -h /nexus-data` | 没清 snapshot，跑了 compact 就有空间 |
| OOM 重启 | `kubectl -n nexus describe pod` | JVM 堆设太小，调 `-Xmx` |