---
title: release 总览
service: release
type: design
env: [all]
version: all
status: active
owner: Morning
updated: 2026-12-14
---

# release

入口：`https://gitlab.corp.local`（制品下载）`　｜　命名空间：`—（规范类）`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 规范类（制品包结构 `release/`） |
| 部署清单 | `release/`、`pipeline/jenkins/` |
| 依赖 | GitLab Package Registry、Harbor |
| 备份覆盖 | 见 `10-平台基础/backup/08-设计/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 定义 `bin/ docs/ manifest.txt md5sum.txt` 结构与安装/升级/回退脚本 |

## 文档索引

### 说明（01-说明/）

- [release-说明](01-说明/release-说明.md) — 制品包契约（bin/docs/manifest/md5）与四种部署方式

### 使用（03-使用/）

- [release-使用手册](03-使用/release-使用手册.md) — 取包、验 md5、二进制/Docker/K8s/Helm 装、升级与回退

### 使用与排障（06-排障/）

- [部署与回滚](06-排障/部署与回滚.md) — ┌───────────────────── 192.168.200.12 (pxe-boot-test-1, 16G / 已用 12G) ──…
- [发布冻结与基线操作手册](06-排障/发布冻结与基线操作手册.md) — bash scripts/gitops/freeze.sh

### 设计文档（08-设计/）

- [制品交付与端到端验收](08-设计/制品交付与端到端验收.md) — 一条 git tag 命令，最终在 GitLab 上留下四样可下载/可追溯的东西：

### 关联与对接（09-对接/）

- [release-对接](09-对接/release-对接.md) — 上下游与对端地址、认证方式、断了什么症状、逐条自检命令

### 脚本（11-脚本/）

- [脚本清单](11-脚本/README.md) — 1 个脚本：安装与变更 0 个、检查 1 个；含执行前提、逐条用途与最小示例

### 运维（10-运维/）

- [release-运维手册](10-运维/release-运维手册.md) — 12 环发布链路、制品包目录与校验规范、发布窗口与冻结

## 缺口

- 无 `02-安装/`：说明与使用已齐，仍缺从零装机步骤（新环境要照 `manifests/` 手搭）
- 无 `05-回退/`：出问题没有回退路径

