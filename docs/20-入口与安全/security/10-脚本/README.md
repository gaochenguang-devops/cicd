# security 脚本清单

本目录收录 `security` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/security/、scripts/secrets/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：本地仓库目录（PowerShell 或 bash 均可），部分项需远端执行
- 依赖工具：bash、python3、git
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `110-security-audit.sh` | 检查 | 基线审计：匿名访问、弱口令、NodePort、RBAC 过宽、Secret 明文、TLS 版本 | 集群可访问 |
| 2 | `scan.py` | 检查 | 扫描工作区与暂存区是否夹带口令、token（与 pre-commit 同规则） | python3 |
| 3 | `install-hooks.sh` | 安装 | 安装 pre-commit 与 pre-push 钩子，阻断含凭据的提交 | 在 git 仓库根执行 |

## 3. 执行示例

```bash
# 装钩子（一次性）
bash install-hooks.sh

# 手工全量扫一遍
python3 scan.py --all

# 安全基线审计
bash 110-security-audit.sh
```

## 4. 注意事项

- 钩子的常见误报：文档里写 user:pass 示例。改成 `user:$VAR` 形式即可通过。
- 审计脚本只读，不改集群；结论按 CRITICAL/HIGH/MEDIUM 分级输出。
