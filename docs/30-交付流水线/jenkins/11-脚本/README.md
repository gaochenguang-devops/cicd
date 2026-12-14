# jenkins 脚本清单

本目录收录 `jenkins` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/jenkins/、scripts/runner/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl、java
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `307-deploy.sh` | 安装 | 部署 Jenkins（JCasC、插件、RBAC、home 挂载 /data/jenkins） | `.env` 有 `JENKINS_ADMIN_PASS`、`LDAP_ADMIN_PASS` |
| 2 | `361-check-casc.sh` | 检查 | 校验 JCasC 生效：任务、凭据、全局库、节点配置是否与仓库一致 | Jenkins 已启动 |
| 3 | `378-verify-e2e.sh` | 检查 | 端到端：拉代码、单测、Sonar、构建、推 Harbor、部署、制品上传 | GitLab 与 Harbor 可用 |
| 4 | `73-runner-install.sh` | 安装 | 安装 GitLab Runner 并注册到 GitLab（供 MR 流水线用） | GitLab 可用，registration token 已取 |
| 5 | `89-check.sh` | 检查 | Runner 健康：在线、并发、标签、最近任务 | Runner 已注册 |

## 3. 执行示例

```bash
# 部署 Jenkins
bash 307-deploy.sh

# 配置是否生效
bash 361-check-casc.sh

# Runner
bash 73-runner-install.sh && bash 89-check.sh
```

## 4. 注意事项

- JCasC 改动后不要手改 UI，会被下一次重载覆盖；改仓库里的 casc 配置再重跑 307。
- 流水线只在 push 带 tag 时由 webhook 触发，没有定时构建，也没有构建号进版本。
