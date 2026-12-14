# release 脚本清单

本目录收录 `release` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `本目录自研（流水线侧逻辑在 jenkins-pipeline/shared-library/vars/）`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：任意 Linux 机（含制品包的机器）
- 依赖工具：bash、tar、md5sum、grep
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `release-verify.sh` | 检查 | 校验制品包：目录结构（bin、docs、manifest.txt、md5sum.txt）、清单字段、md5 逐条比对 | 已从 GitLab 下载 tar.gz 制品 |

## 3. 执行示例

```bash
# 下载后先验包，再解压使用
bash release-verify.sh maven-demo-1.0.73-73e98b6a.tar.gz

# 期望输出
#   1. 必需路径 ... 全 OK
#   2. manifest.txt 含 VERSION/COMMIT/BUILD_TIME/IMAGE
#   3. md5 校验 31 条全部一致
#   结论：PASS=13 FAIL=0
```

## 4. 注意事项

- 制品下载地址统一用 `https://gitlab.corp.local/`，不要用 IP。
- 版本号规则 `tag-sha8`，例如 `1.0.73-73e98b6a`；包内 manifest 记录 commit、构建时间、镜像 digest。
