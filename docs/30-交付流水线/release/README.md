---
title: release 总览
service: release
type: design
env: [all]
version: all
status: active
owner: 高晨光
updated: 2026-12-13
---

# release

入口：`https://gitlab.corp.local`（制品下载）`　｜　命名空间：`—（规范类）`

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 规范类（制品包结构 `release/`） |
| 部署清单 | `release/`、`jenkins-pipeline/` |
| 依赖 | GitLab Package Registry、Harbor |
| 备份覆盖 | 见 `10-平台基础/backup/design/全栈备份与恢复方案.md` |

## 环境矩阵

| 环境 | 部署清单 | 入口 | 备注 |
|---|---|---|---|
| dev | 同 prod | 同 | 单集群共用，无独立实例 |
| test | 同上 | 同上 | 同上 |
| prod | 同上 | 同上 | 定义 `bin/ docs/ manifest.txt md5sum.txt` 结构与安装/升级/回退脚本 |

## 文档索引

### 使用与排障（runbook/）

- [部署与回滚](runbook/部署与回滚.md) — ┌───────────────────── 192.168.200.12 (pxe-boot-test-1, 16G / 已用 12G) ──…
- [发布冻结与基线操作手册](runbook/发布冻结与基线操作手册.md) — bash scripts/gitops/freeze.sh

### 设计文档（design/）

- [制品交付与端到端验收](design/制品交付与端到端验收.md) — 一条 git tag 命令，最终在 GitLab 上留下四样可下载/可追溯的东西：

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径

