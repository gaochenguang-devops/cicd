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

入口：**待填**　｜　命名空间：**待填**

## 快速信息

| 项 | 值 |
|---|---|
| 当前版本 | 待填（对照 `manifests/` 里的镜像 tag） |
| 部署清单 | `manifests/release/` 待确认 |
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

### 使用与排障（runbook/）

- [部署与回滚](runbook/部署与回滚.md) — ┌───────────────────── 192.168.200.12 (pxe-boot-test-1, 16G / 已用 12G) ──…
- [发布冻结与基线操作手册](runbook/发布冻结与基线操作手册.md) — bash scripts/gitops/freeze.sh

### 设计文档（design/）

- [制品交付与端到端验收](design/制品交付与端到端验收.md) — 一条 git tag 命令，最终在 GitLab 上留下四样可下载/可追溯的东西：

## 缺口

- 无 `install/`：新环境无法从零搭起来
- 无 `rollback/`：出问题没有回退路径

