# kubernetes 脚本清单

本目录收录 `kubernetes` 的安装与检查脚本，随文档一起归档，保证离线可交付。权威副本在仓库 `scripts/k8s/、scripts/healthcheck/`，本目录是快照：改脚本请改源目录，再同步回本目录。

## 1. 使用前提

- 执行位置：root@192.168.200.12（集群唯一节点 pxe-boot-test-1）
- 依赖工具：bash、kubeadm、containerd、kubectl
- 凭据：从仓库根 `.env` 读取后注入环境变量；脚本内只保留 `__PLACEHOLDER__` 占位或 `$变量` 引用，不含明文
- 远端执行：`python scripts\tools\ssh_exec.py "<命令>" --script <本地脚本> --timeout 300`

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `01-prepare.sh` | 安装 | 装前置包、关 swap、写内核参数、配 containerd 与镜像加速 | Rocky 8+ 干净系统，可访问内网 yum 源 |
| 2 | `02-precheck-images.sh` | 检查 | 预拉 kubeadm 所需镜像并核对版本 | 已用 `kubeadm config images list` 拿到版本号 |
| 3 | `03-kubeadm-init.sh` | 安装 | kubeadm init 单节点控制面，装 CNI，去控制面污点 | 01/02 全部通过 |
| 4 | `04-cni.sh` | 安装 | 安装 Calico，Pod 网段 10.244.0.0/16 | 控制面 Ready |
| 5 | `60-full-check.sh` | 检查 | 全栈体检：节点、Pod、PVC、证书、磁盘、端口，一次出结论 | 集群运行中 |
| 6 | `901-export-releases.sh` | 导出 | 遍历全部 helm release，落盘 manifest / values / metadata 三件套 | helm 已配置 kubeconfig |
| 7 | `902-restore-chart.sh` | 恢复 | 单个 release 反查 chart 名与版本，还原 chart 源码 + values + 渲染清单 | 本地缓存有 tgz，或提供 `REPO_URL` |

## 3. 执行示例

```bash
# 全新节点一键初始化
bash 01-prepare.sh && bash 02-precheck-images.sh && bash 03-kubeadm-init.sh && bash 04-cni.sh

# 日常体检（最常用）
bash 60-full-check.sh            # 逐项 OK/FAIL
bash 60-full-check.sh --brief    # 只看结论行

# helm release 反查（chart 源码丢了时）
bash 901-export-releases.sh                      # 全部 release 导出到 /root/helm-snapshots
bash 902-restore-chart.sh harbor harbor          # 单个 release 还原 chart + values + rendered
REPO_URL=https://helm.goharbor.io bash 902-restore-chart.sh harbor harbor   # 缓存没有时走在线
```

## 4. 注意事项

- 03-kubeadm-init.sh 会写 `/etc/kubernetes`，重跑前先 `kubeadm reset -f`。
- 节点 hostname 必须是 `pxe-boot-test-1`，否则证书 SAN 不匹配，kubectl 会连不上。
- 901/902 只读不写：只执行 `helm get` / `helm list` / `tar`，不碰集群。重建时 `rendered.yaml` 才是权威，`helm template` 重渲染会让随机 Secret 全变。
