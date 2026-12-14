---
title: sonarqube 总览
service: sonarqube
type: design
env: [all]
version: 10.7
status: active
owner: Morning
updated: 2026-12-14
---

# sonarqube

入口：`https://sonar.corp.local`　｜　命名空间：`sonar`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 10.7-community + postgres:16 |
| 部署清单 | `manifests/sonar/` |
| 依赖 | PostgreSQL（PVC 5Gi）、PVC `sonar-data` 10Gi、`sonar-plugins` 1Gi |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 质量门禁已接入 Jenkins 共享库；官方不支持降级 |

## 文档索引

### 说明（01-说明/）

- [sonarqube-说明](01-说明/sonarqube-说明.md) — 质量门禁、New Code 口径、Community 版的三条限制

### 使用（03-使用/）

- [sonarqube-使用手册](03-使用/sonarqube-使用手册.md) — 跑扫描、读门禁条件、定位到文件行、改阈值

### 安装部署（02-安装/）

- [Sonar与Artifactory](02-安装/Sonar与Artifactory.md) — 远端脚本统一用本机 ssh_exec.py 执行（含引号的复杂命令一定写成 .sh 再 --script，否则 argparse 会炸）：

### 回退方案（05-回退/）

- [SonarQube-回退](05-回退/SonarQube-回退.md) — DB migration 与 ES 索引都是单向，只能整体恢复到备份点；恢复顺序必须先 PG 后 ES

### 关联与对接（09-对接/）

- [sonarqube-对接](09-对接/sonarqube-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 3 个脚本：安装与变更 3 个、检查 0 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [sonarqube-运维手册](10-运维/sonarqube-运维手册.md) — 系统状态判读、ES 单节点 YELLOW 属正常、门禁卡住排查

## 缺口

- 无 `06-排障/`：日常操作和排障没有依据

