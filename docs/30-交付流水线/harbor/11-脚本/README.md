# harbor 脚本清单

本目录收录 `harbor` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/harbor/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、docker 或 podman、curl
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `66-harbor-install.sh` | 安装 | 部署 Harbor（helm 或 compose，含 PVC、Secret、入口） | `.env` 有 `HARBOR_ADMIN_PASS` |
| 2 | `67-harbor-check.sh` | 检查 | 健康检查：核心组件、项目、机器人账号、证书 | Harbor 已启动 |
| 3 | `72-harbor-smoke.sh` | 检查 | 冒烟：docker login、push、pull、删 tag 全链路 | 已有一个测试项目 |
| 4 | `70-trivy-db-offline.sh` | 安装 | 离线导入 Trivy 漏洞库（内网无法直连外网时必用） | 已下载 trivy-db 包 |

## 3. 执行示例

```bash
# 安装 + 检查
bash 66-harbor-install.sh && bash 67-harbor-check.sh

# 冒烟（会真的 push 一个测试镜像）
bash 72-harbor-smoke.sh

# 内网环境导漏扫库
bash 70-trivy-db-offline.sh
```

## 4. 注意事项

- 镜像 tag 规则：`<应用>:<tag>-<sha8>`，不含 Jenkins 构建号；脚本按此规则校验。
- Trivy 扫描结果通过 Harbor API `scan_overview` 读取，流水线按 Critical=0 放行。
