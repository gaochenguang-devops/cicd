---
title: sonarqube 总览
service: sonarqube
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# sonarqube

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/sonarqube/` 待确认 |
| 依赖 | 待填 |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 待填 | | |
| test | 待填 | | |
| prod | 待填 | | |

> 环境差异只写进本表，不要把同一篇文档复制成四份。

## 文档索引

### 安装部署（install/）

- [Sonar与Artifactory](install/Sonar与Artifactory.md) — 远端脚本统一用本机 ssh_exec.py 执行（含引号的复杂命令一定写成 .sh 再 --script，否则 argparse 会炸）：

### 回退方案（rollback/）

- [SonarQube-回退](rollback/SonarQube-回退.md) — DB migration 与 ES 索引都是单向，只能整体恢复到备份点；恢复顺序必须先 PG 后 ES

## 缺口

- 无 `runbook/`：日常操作和排障没有依据

