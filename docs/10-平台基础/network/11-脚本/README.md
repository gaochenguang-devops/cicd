# network 脚本清单

本目录收录 `network` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `本目录自研（仓库 scripts/ 下无对应目录）`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：任意能 kubectl 且能解析 corp.local 的机器，通常是 root@192.168.200.12
- 依赖工具：bash、kubectl、curl、getent
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `network-check.sh` | 检查 | 五段只读体检：CoreDNS 就绪、Service 无 Endpoints、域名是否解析到 VIP、443 连通、NodePort 残留 | kubectl 可用；`GATEWAY_VIP` 默认 192.168.200.210 |

## 3. 执行示例

```bash
# 全量检查
bash network-check.sh

# 只查两个域名
bash network-check.sh jenkins.corp.local kibana.corp.local
```

## 4. 注意事项

- 「Service 有端口但无 Endpoints」是 502 的第一大原因，脚本第 2 段会直接列出来。
- 脚本纯只读，可以随时在生产上跑。
