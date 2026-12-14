# artifactory 脚本清单

本目录收录 `artifactory` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/sonar-jfrog/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl、md5sum
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `961-artifactory-prepare.sh` | 安装 | 宿主机前置：sysctl、数据目录 /data/artifactory、Elastic 参数（原 961-deploy.sh） | 节点有 /data 盘 |
| 2 | `1006-artifact-verify.sh` | 检查 | 制品校验：上传、下载、md5 比对，验证仓库读写与权限 | Artifactory 已部署，账号可用 |

## 3. 执行示例

```bash
# 前置 + 校验
bash 961-artifactory-prepare.sh
bash 1006-artifact-verify.sh
```

## 4. 注意事项

- 本目录的 `961-artifactory-prepare.sh` 是原 `961-deploy.sh` 的改名副本，只做宿主机准备，不做 K8s 部署。
- 仓库地址 artifactory.corp.local，docker 仓库走 Harbor，Maven 私服走 Nexus，Artifactory 只保留通用制品。
