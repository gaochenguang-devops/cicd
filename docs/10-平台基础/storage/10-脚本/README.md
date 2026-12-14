# storage 脚本清单

本目录收录 `storage` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/maintenance/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12（宿主机磁盘与 podman 操作）
- 依赖工具：bash、lsblk、mkfs.xfs、podman
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `141-init-backup-disk.sh` | 安装 | 初始化 sde 盘：分区、xfs、写 fstab、挂到 /data/backup | sde 为空盘且未挂载 |
| 2 | `142-migrate-backup-to-sde.sh` | 升级/迁移 | 把旧 /data/backup 数据搬到 sde 新挂载点并校验文件条数 | 141 已完成 |
| 3 | `140-cleanup-ceph-podman.sh` | 检查/清理 | 停掉残留 ceph 与 node-exporter 容器，清卷、清镜像 | 确认这些容器不再被使用 |

## 3. 执行示例

```bash
# 先看盘再动手
lsblk -f

# 初始化 sde
bash 141-init-backup-disk.sh

# 清理 podman 残留
bash 140-cleanup-ceph-podman.sh --dry-run   # 先看要删什么
bash 140-cleanup-ceph-podman.sh
```

## 4. 注意事项

- 141 会改 `/etc/fstab`，改完务必 `mount -a` 验证一次再重启。
- 140 支持 `--dry-run`，生产先跑 dry-run 看清单。
