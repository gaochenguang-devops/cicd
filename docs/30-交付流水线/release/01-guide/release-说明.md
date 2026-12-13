---
title: Release 是什么
service: release
type: guide
env: [dev, test, prod]
version: 1.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: release/
---

# Release 是什么

## 1. 一句话

**制品包的规格与流转**：把「镜像地址 + 说明文档 + 安装/升级/回退脚本 + 校验清单」打成一个 tar.gz，传到 GitLab，谁拿到包都能离线部署、升级、回退。

它不是一个部署的服务，而是一套**产物契约**。名字里的 `release/` 指的就是包里的目录结构。

## 2. 解决什么 / 不解决什么

| 解决 | 不解决 |
|---|---|
| 一个包搞定部署（二进制/Docker/K8s/Helm 四种方式） | 不解决环境差异（网络/证书/存储类） |
| 版本可追溯（tag + commit hash，不是构建号） | 不做自动部署（那是 Jenkins/ArgoCD） |
| 完整性可校验（md5sum.txt） | 不做增量升级（包是全量） |
| 离线可交付（不依赖内网 registry 也能装） | 不做镜像同步（镜像仍需从 Harbor 拉） |

## 3. 在你这套环境里长什么样

```
Jenkins 构建 v1.0.10（sha c18fa270）
   │ buildReleasePackage()
   ▼
maven-demo-1.0.10-c18fa270/
├── bin/
│   └── myapp                  # 启动包装脚本（读同目录的 jar）
├── docs/
│   ├── README.md              # 这是什么、包里有什么
│   ├── install.md             # 四种部署方式
│   ├── upgrade.md             # 升级步骤 + 前置检查
│   └── rollback.md            # 回退步骤 + 数据注意
├── manifest.txt               # 文件清单 + 镜像 digest + tag + sha
└── md5sum.txt                 # 逐文件 md5（含 manifest 自身）
   │
   ▼ 上传 GitLab Generic Package
https://gitlab.corp.local/root/cicd/-/packages/
```

| 项 | 值 |
|---|---|
| 包名 | `maven-demo-<tag>-<sha8>.tar.gz` |
| 大小 | 约 32 个文件，压缩后 20~25MB |
| 存放位置 | GitLab 项目 4（`root/cicd`）的 Generic Package |
| 下载地址 | `https://gitlab.corp.local/...`（**不是** `192.168.200.12`） |
| 版本标识 | tag + sha8，**不含 Jenkins 构建号** |

## 4. 必须知道的 4 个概念

**Generic Package**：GitLab 的一种包类型，可以存任意文件，用 `项目ID + 包名 + 版本 + 文件名` 定位。它自带下载页和 API，省得自己搭文件服务器。

**manifest.txt**：包的「身份证」。里面有每个文件的路径、大小、sha256，以及镜像的完整 `repo@sha256:...` digest。**回退时以它为准**，不要凭日志猜。

**md5sum.txt**：逐文件 md5，`md5sum -c` 一条命令验完。它和 manifest 的分工：manifest 给人看、给脚本读；md5sum 给 `-c` 用。

**全量包**：每版都是完整的，不含「相对上一版的差异」。所以升级不需要按顺序一版一版升——但从任何版本回退到任何版本都只是「解开另一个包」。

## 5. 它和谁有关系

| 关系 | 说明 |
|---|---|
| Jenkins | 生产者（打包 + 上传） |
| GitLab | 存储 + 下载入口 |
| Harbor | 包里的镜像地址指向它 |
| ArgoCD | 消费方之一（Helm 部署用包里的 values） |
| backup | 包本身不需要备份（GitLab 有），但 GitLab 的包存储要备份 |

## 6. 从哪进去

| 用途 | 地址 |
|---|---|
| 包列表页 | `https://gitlab.corp.local/root/cicd/-/packages` |
| 单包下载 | 页面上点文件名，或走 API |
| API 列表 | `GET https://gitlab.corp.local/api/v4/projects/4/packages?package_type=generic` |

## 7. 出问题先看哪

| 症状 | 第一反应 |
|---|---|
| 上传 422 `tag does not exist` | Release 引用了一个还没 push 的 tag |
| 上传 403 | `GITLAB_PAT` 过期或 scope 不够（要 `api`） |
| `md5sum -c` 有 FAILED | 传输损坏，重新下载；连续失败看 GitLab 磁盘 |
| 包里缺文件 | 打包脚本的 glob 没匹配到（`target/*.jar` 路径变了） |
| 下载地址是 IP | 用了 `192.168.200.12`，应改 `gitlab.corp.local` |

## 8. 该读哪篇

| 想知道 | 读 |
|---|---|
| 怎么取包、怎么验、怎么用 | [`03-usage/release-使用手册.md`](../03-usage/release-使用手册.md) |
| 包内容与端到端验收实测 | [`08-design/制品交付与端到端验收.md`](../08-design/制品交付与端到端验收.md) |
| 部署与回退的完整操作 | [`06-runbook/部署与回滚.md`](../06-runbook/部署与回滚.md) |
| 发布冻结（禁发窗口） | [`06-runbook/发布冻结与基线操作手册.md`](../06-runbook/发布冻结与基线操作手册.md) |
