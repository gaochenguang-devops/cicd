# helm 脚本清单

本目录收录 Helm 层面的**反查与恢复**脚本。权威副本在仓库 `scripts/helm/`，`docs/10-平台基础/kubernetes/11-脚本/` 是快照：改脚本请改源目录，再同步回文档目录。

适用场景：chart 源码目录或 values 文件丢了，但 release 还在集群里跑着——把运行态还原成可读、可改、可重建的文件，集群零改动。

## 1. 使用前提

- 执行位置：root@192.168.200.12
- 依赖工具：bash、helm 3.x、tar、sed、kubectl
- 远端执行：`python scripts\tools\ssh_exec.py --script scripts\helm\<脚本> --timeout 300`
- 不改集群：这两个脚本只读（`helm get` / `helm list` / `tar`），不执行 install/upgrade/delete

## 2. 脚本清单

| # | 脚本 | 类型 | 作用 | 前置条件 |
|---|---|---|---|---|
| 1 | `901-export-releases.sh` | 导出 | 遍历全部 release，落盘 manifest / values / metadata 三件套 | helm 已配置 kubeconfig |
| 2 | `902-restore-chart.sh` | 恢复 | 针对单个 release 反查 chart 名与版本，还原 chart 源码 + values + 渲染清单 | 本地缓存有 tgz，或提供 `REPO_URL` |

## 3. 执行示例

```bash
# 全部 release 导出到 /root/helm-snapshots（13 个 release 约 20 秒）
bash 901-export-releases.sh

# 指定输出目录
bash 901-export-releases.sh /root/backup-$(date +%F)

# 单个 release 还原：chart 源码 + values + rendered
bash 902-restore-chart.sh harbor harbor

# 缓存被清掉了，走在线仓库
REPO_URL=https://helm.goharbor.io bash 902-restore-chart.sh harbor harbor
```

## 4. 产物说明

`902` 执行后目录长这样：

```
<输出目录>/
├── chart/<chart名>/      Chart.yaml + values.yaml + templates/（来自 tgz，与安装时逐字节一致）
├── values.yaml           线上用户 values（helm get values -o yaml）
└── rendered.yaml         线上渲染结果（helm get manifest，30 个对象 / 1787 行）
```

## 5. 注意事项

- **`rendered.yaml` 是唯一权威**。`helm template` 重新渲染会让 `randAlphaNum` / `genCA` / `genSignedCert` 生成的 Secret 全部变化（TLS 私钥、CSRF_KEY、JOBSERVICE_SECRET、REGISTRY_HTTP_SECRET、REGISTRY_HTPASSWD），重装后必须用旧 Secret 覆盖回去，否则组件间认证失败。
- `helm get values` 必须带 `-o yaml`，否则输出带 `USER-SUPPLIED VALUES:` 标题行，不是合法 YAML。
- 版本号一律以 `helm get metadata` 的 `version` 为准，不要装 latest。
- 自研 chart（如 `maven-demo`）不在 Helm 缓存里，源码以 Git 仓库为准：`pipeline/jenkins/demo-maven/helm/maven-demo/`。

## 相关

- 方法论：[Helm release 反查与 chart 恢复](../../docs/10-平台基础/kubernetes/06-排障/Helm-release反查与chart恢复.md)
- harbor 实例产物：[manifests/harbor/helm/](../../manifests/harbor/helm/)
