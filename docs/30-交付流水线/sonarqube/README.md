---
title: sonarqube 总览
service: sonarqube
type: design
env: [all]
version: 10.7
status: active
owner: 高晨光
updated: 2026-12-13
---

# sonarqube

入口：`https://sonar.corp.local`　｜　命名空间：`sonar`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 10.7-community + postgres:16 |
| 部署清单 | `manifests/sonar/` |
| 依赖 | PostgreSQL（PVC 5Gi）、PVC `sonar-data` 10Gi、`sonar-plugins` 1Gi |
| 备份覆盖 | 见 `10-平台基础/backup/08-design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 质量门禁已接入 Jenkins 共享库；官方不支持降级 |

## 文档索引

### 说明（01-guide/）

- [sonarqube-说明](01-guide/sonarqube-说明.md) — 质量门禁、New Code 口径、Community 版的三条限制

### 使用（03-usage/）

- [sonarqube-使用手册](03-usage/sonarqube-使用手册.md) — 跑扫描、读门禁条件、定位到文件行、改阈值

### 安装部署（02-install/）

- [Sonar与Artifactory](02-install/Sonar与Artifactory.md) — 远端脚本统一用本机 ssh_exec.py 执行（含引号的复杂命令一定写成 .sh 再 --script，否则 argparse 会炸）：

### 回退方案（05-rollback/）

- [SonarQube-回退](05-rollback/SonarQube-回退.md) — DB migration 与 ES 索引都是单向，只能整体恢复到备份点；恢复顺序必须先 PG 后 ES

### 关联与对接（09-interop/）

- [sonarqube-对接](09-interop/sonarqube-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

