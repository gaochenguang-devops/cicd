# sonarqube 脚本清单

本目录收录 `sonarqube` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/sonar-jfrog/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、kubectl、curl、jq
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `994-sonar-setup.sh` | 安装 | 初始化 SonarQube：改管理员密码、装中文包、建项目与 token | SonarQube 已启动 |
| 2 | `996-sonar-gate2.sh` | 安装 | 配置质量门禁条件（覆盖率、重复率、阻断问题数）并绑定到项目 | 项目已存在 |
| 3 | `991-sonar-baseurl.sh` | 检查 | 校验 `sonar.core.serverBaseURL` 等外部地址是否为域名，避免扫描报告链接指向 IP | Sonar 已就绪 |

## 3. 执行示例

```bash
# 初始化 + 门禁
bash 994-sonar-setup.sh && bash 996-sonar-gate2.sh

# 外部地址检查
bash 991-sonar-baseurl.sh
```

## 4. 注意事项

- 门禁结果为 `ERROR` 时流水线立即失败，不会继续构建镜像。
- 管理员密码、token 从 `.env` 的 `SONAR_TOKEN` 注入，不要写进 Jenkinsfile。
