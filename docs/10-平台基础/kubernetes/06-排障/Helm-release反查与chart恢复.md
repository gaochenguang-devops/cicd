---
title: Helm release 反查与 chart 恢复
service: kubernetes
type: runbook
env: [all]
version: 1.32.13
status: active
owner: Morning
updated: 2026-12-15
---

# Helm release 反查与 chart 恢复

> 场景：chart 源码目录、values 文件被误删，或安装时压根没留档，但**应用还在集群里正常运行**。
> 目标：把「当前跑着的这套东西」还原成可读、可改、可重新部署的文件，**集群零改动**。
> 本文所有命令都在 `root@192.168.200.12` 上执行，可直接粘贴。

## 1. 先分清三样东西，别混

Helm 的部署由三部分组成，丢的往往只是其中一两样：

| 组成 | 是什么 | 丢了会怎样 | 从哪找回来 |
|---|---|---|---|
| **chart 源码** | `Chart.yaml` + `templates/` + `values.yaml` 模板 | 不能改配置、不能升级 | 本地缓存 tgz / 远端仓库 / Git |
| **values** | 安装时 `-f` 传的自定义值 | 重建时全是默认值，端口、密码、PVC 全错 | `helm get values` |
| **渲染结果** | 合并 values 后生成的 k8s 对象 | 无（它本来就在集群里跑着） | `helm get manifest` |

**关键认知**：`helm get manifest` 和 `helm get values` 是 Helm 存在 release Secret 里的历史记录，**跟 chart 源码在不在完全无关**。所以「chart 目录没了」从来不影响你拿到运行态的准确描述。

## 2. 三条命令，覆盖 90% 场景

```bash
# 1）渲染后的完整清单 —— 唯一可信的「当前状态」
helm get manifest harbor -n harbor > harbor-rendered.yaml

# 2）安装时的自定义 values —— 重建必需
helm get values harbor -n harbor -o yaml > harbor-values.yaml

# 3）chart 名与精确版本 —— 决定去哪拿源码
helm get metadata harbor -n harbor -o yaml
```

`-o yaml` 不能省。不加它输出会带 `USER-SUPPLIED VALUES:` 这样的标题行，**不是合法 YAML**，没法直接喂给 `helm -f`。

## 3. chart 源码去哪拿：优先级顺序

**① 本地 Helm 缓存（最常见，且最容易被忘）**

每次 `helm install` / `helm pull` 都会把 chart 包留在 `~/.cache/helm/repository/`：

```bash
ls -1 ~/.cache/helm/repository/*.tgz
# 本环境实测存有：cert-manager-v1.21.3 / harbor-1.19.4 / ingress-nginx-4.15.1
#                 kiali-server-2.36.0 / rancher-2.13.3
```

一个 tgz 解开就是完整 chart，和当初装的**逐字节一致**：

```bash
mkdir -p chart && tar -xzf ~/.cache/helm/repository/harbor-1.19.4.tgz -C chart
# → chart/harbor/{Chart.yaml,values.yaml,templates/,...}
```

**② 远端仓库按版本号拉（缓存被清了就用这个）**

```bash
helm pull goharbor/harbor --version 1.19.4 --untar --untardir chart
```

仓库名从 `helm repo list` 对；版本号必须用 `helm get metadata` 里的 `version`，**不能装 latest**——跨小版本升级会带进新的默认值和资源变更。

**③ 自研 chart 去 Git 找**

本仓库所有自研 chart 都在 `pipeline/` 下（如 `pipeline/jenkins/demo-maven/helm/maven-demo/`），直接 checkout 对应 commit 即可。

**④ 以上全没有 → 只能反推（下下策）**

把 `helm get manifest` 整份塞进一个最小 chart：

```bash
mkdir -p rebuilt/templates
cat > rebuilt/Chart.yaml <<'EOF'
apiVersion: v2
name: rebuilt
version: 0.0.1
EOF
cp harbor-rendered.yaml rebuilt/templates/all.yaml
helm lint rebuilt    # 能过就说明语法合法
```

代价必须说清：**所有值都硬编码进了模板**，改一个副本数要动 YAML 本身，等于退化成 `kubectl apply`。只适合"先保命、后面再重写"。

## 4. 最大的坑：随机生成的 Secret 不可复现

这是本文最重要的一节。很多 chart 在模板里用 `randAlphaNum`、`genCA`、`genSignedCert` 生成密钥，**Helm 把这些值固化进 release，但每次 `helm template` 都会重新随机**。

本环境实测（harbor，用「缓存 tgz + 线上 values」重新渲染，与线上清单逐行 diff）：

```
结果：存在差异，差异全部集中在 7 个随机字段
  secret / tls.key / tls.crt      ← genCA / genSignedCert 生成的 CA 与私钥
  CSRF_KEY                        ← randAlphaNum 32
  JOBSERVICE_SECRET               ← randAlphaNum 16
  REGISTRY_HTTP_SECRET            ← randAlphaNum 16
  REGISTRY_HTPASSWD               ← randAlphaNum 生成的 registry 认证
其余 1780 行（对象结构、Service 端口、ConfigMap、PVC 引用、镜像 tag、资源限制）完全一致
```

**后果**：如果直接 `helm uninstall` 再 `helm install`，新装的 Secret 全是新随机值，但 PVC 里的数据还是旧的——registry 的 htpasswd、jobservice 的共享密钥对不上，表现为 **portal 能打开但推拉镜像 401、任务日志刷不出来**。

**正确做法**：重装后立刻用旧清单里的 Secret 覆盖回去。

```bash
# 从旧清单里把 Secret 单独切出来（按 --- 分段，只保留 kind: Secret）
awk 'BEGIN{RS="---\n"} /kind: Secret/{print "---"; print}' harbor-rendered.yaml > harbor-secrets.yaml
kubectl apply -f harbor-secrets.yaml
kubectl -n harbor rollout restart deploy/harbor-core deploy/harbor-jobservice
```

所以结论一句话：**`rendered.yaml` 是唯一权威，`helm template` 的输出只能用来验结构，不能拿来当真**。

**入库注意**：`helm get manifest` 里的 Secret 是 base64，解码就是明文（管理员口令、registry htpasswd、TLS 私钥）。放进 Git 前必须把 Secret 的 `data` 值统一替换成 `__REDACTED__`，真实值只留服务器——否则凭据扫描会直接挡住提交（本项目 `.pre-commit` 就会拦），而且密码一轮换这份副本立刻过期。

## 5. 五种场景，对号入座

| 你的情况 | 要做的事 | 需要多久 |
|---|---|---|
| 只想备份一份 YAML 存档 | `helm get manifest` + `helm get values` | 1 分钟 |
| chart 目录丢了，但不想动集群 | 缓存 tgz 解开 + values 落盘，**什么都不装** | 2 分钟 |
| 要改配置再升级 | 上面 + `helm upgrade -f values.yaml` | 5 分钟 |
| 要迁到另一套集群 | 上面 + 处理随机 Secret（第 4 节） | 20 分钟 |
| 自研 chart 源码彻底没了 | Git 找回；没有就反推（第 3 节 ④） | 看复杂度 |

## 6. 一把梭脚本

仓库里有两个现成脚本，不用记命令：

```bash
# 导出全部 release（13 个，含 values / metadata），默认落到 /root/helm-snapshots
bash scripts/helm/901-export-releases.sh

# 单个 release 反查还原：chart 源码 + values + rendered，一条命令齐活
bash scripts/helm/902-restore-chart.sh harbor harbor
# 缓存里没有时走在线：REPO_URL=https://helm.goharbor.io bash scripts/helm/902-restore-chart.sh harbor harbor
```

本次实测输出（harbor）：

```
release=harbor  namespace=harbor  chart=harbor  version=1.19.4
chart 源码：从本地缓存还原（/root/.cache/helm/repository/harbor-1.19.4.tgz）

已生成：
  .../chart/harbor/     chart 源码（Chart.yaml + values.yaml + templates/）
  .../values.yaml       线上用户 values          46 行
  .../rendered.yaml     线上渲染结果           1787 行 / 30 个对象
```

## 7. 验收：确认恢复出来的东西是对的

```bash
# ① 结构对得上（对象数、类型分布）
grep '^kind:' rendered.yaml | sort | uniq -c | sort -rn
# 实测：8 Service / 7 Secret / 7 ConfigMap / 5 Deployment / 3 StatefulSet = 30

# ② chart 能通过 lint（语法合法，不带任何集群副作用）
helm lint chart/harbor -f values.yaml

# ③ 渲染结果与线上只差随机项（差在哪要能解释）
helm template harbor chart/harbor -n harbor -f values.yaml > /tmp/check.yaml
diff rendered.yaml /tmp/check.yaml | grep '^[<>]' | grep -v 'secret\|tls\.\|CSRF_KEY\|JOBSERVICE_SECRET\|REGISTRY_HTTP_SECRET\|REGISTRY_HTPASSWD'
# 没有输出（除随机项外）才算恢复正确

# ④ release 本身没被动过
helm history harbor -n harbor | tail -3
```

第 ③ 步是关键：**差异必须能逐条解释成"随机生成"**，解释不了说明 values 没拿全。

## 8. 别再丢：把快照变成习惯

- 每次 `helm upgrade` 后跑一次 `901-export-releases.sh`，把 `values.yaml` 提交到仓库
- 自研 chart 一律进 Git，**chart 源码不进 Git 等于没有**
- 第三方 chart 除了 tgz，额外记一行版本号（`helm list -A` 的输出存档即可）

## 相关

- 脚本：[`scripts/helm/901-export-releases.sh`](../../../../scripts/helm/901-export-releases.sh) / [`902-restore-chart.sh`](../../../../scripts/helm/902-restore-chart.sh)
- harbor 实例产物：[`manifests/harbor/helm/`](../../../../manifests/harbor/helm/)
- harbor 运维：[harbor-运维手册](../../../30-交付流水线/harbor/10-运维/harbor-运维手册.md)
