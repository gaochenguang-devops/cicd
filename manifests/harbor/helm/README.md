---
title: harbor helm 部署物（chart + values + 运行态清单）
service: harbor
type: config
env: [all]
version: harbor-1.19.4
status: active
owner: Morning
updated: 2026-12-15
---

# harbor helm 部署物

> 本目录是 **2026-12-15 从运行中的 release 反查还原**出来的，不是最初安装时的原始文件。
> 用途：让 harbor 重新变成「可改、可升级、可重建」的状态，而不是只能看不能动。

## 目录内容

| 文件 | 是什么 | 怎么来的 |
|---|---|---|
| `values.yaml` | 安装时的自定义 values（46 行） | `helm get values harbor -n harbor -o yaml` |
| `rendered.yaml` | 渲染后的 30 个 k8s 对象（**入库版已脱敏**） | `helm get manifest` 后把 Secret 值替换为 `__REDACTED__` |
| `harbor-1.19.4.tgz` | chart 原始包（54217 字节） | 来自 `~/.cache/helm/repository/` |

**为什么入库版要脱敏**：`helm get manifest` 的 Secret 是 base64，解码就是明文口令（管理员密码、registry htpasswd、TLS 私钥）。这份东西进 Git 等于把密码写进历史，而密码一旦轮换它又立刻过期——所以库里只留结构，真值留在服务器。

**真实值在哪**：

```bash
root@192.168.200.12:/root/helm-snapshots/harbor/harbor-rendered.yaml   # 未脱敏，1787 行
root@192.168.200.12:/root/helm-snapshots/harbor/harbor-values-all.yaml # 含 computed values
```

要重建 Secret 时从服务器这份里切，不要用仓库里的 `rendered.yaml`（密钥为空会直接把服务弄挂）。

对照：`../10-trivy-pv.yaml` 是 Trivy 扫描库的 PV/PVC，安装前就要先建好（chart 里只做 `existingClaim` 引用）。

## 当前实例的关键参数

```
chart       harbor 1.19.4     appVersion 2.15.4      release 版本 5
命名空间     harbor
入口        https://harbor.corp.local（30090 NodePort 已停用）
存储        harbor-registry-pvc / harbor-database-pvc / harbor-joblog-pvc（existingClaim）
组件        内置 PostgreSQL + Valkey + Trivy，各 1 副本，notary 关闭
Trivy       走内网镜像源 192.168.200.12 拉取 trivy-db / trivy-java-db
```

完整 values 见 `values.yaml`，与线上逐项一致。

## 怎么用这份东西

**升级 / 改配置**（release 不动，只改值）：

```bash
cd manifests/harbor/helm

# 口令不落盘，用 --set 注入（脚本里的 __HARBOR_ADMIN_PASS__ 会被 ssh_exec 预渲染）
helm upgrade harbor ./harbor-1.19.4.tgz -n harbor \
  -f values.yaml \
  --set harborAdminPassword="__HARBOR_ADMIN_PASS__" \
  --dry-run          # 先看 diff，确认无误再去掉 --dry-run
```

**完整重建**（换集群 / 灾难恢复）：必须先读第 4 节，否则会 401。

```bash
kubectl apply -f ../10-trivy-pv.yaml          # PVC 要先有
helm install harbor ./harbor-1.19.4.tgz -n harbor \
  -f values.yaml --set harborAdminPassword="__HARBOR_ADMIN_PASS__"
kubectl apply -f harbor-secrets.yaml          # 见下方「随机 Secret」，必须用服务器上的未脱敏清单生成
kubectl -n harbor rollout restart deploy/harbor-core deploy/harbor-jobservice
```

**只想应急顶一下**（chart 都不想碰，纯 YAML）：

```bash
# 用服务器上的未脱敏清单，仓库里这份是脱敏的、不能 apply
kubectl apply -f /root/helm-snapshots/harbor/harbor-rendered.yaml
```

## 随机 Secret：重建时必踩的坑

chart 里有 5~7 个字段是模板函数随机生成的，**每次 install 都会变**：

`secret` / `tls.key` / `tls.crt`（genCA、genSignedCert 生成）、`CSRF_KEY`、`JOBSERVICE_SECRET`、`REGISTRY_HTTP_SECRET`、`REGISTRY_HTPASSWD`

而 PVC 里的数据是旧的，两边对不上就会出现 **portal 能登录、推拉镜像 401、任务日志空白**。

重建后立刻把旧 Secret 覆盖回去：

```bash
# 从服务器上的未脱敏清单切出 Secret（仓库里这份是 __REDACTED__，切出来是空的）
awk 'BEGIN{RS="---\n"} /kind: Secret/{print "---"; print}' \
  /root/helm-snapshots/harbor/harbor-rendered.yaml > harbor-secrets.yaml
kubectl apply -f harbor-secrets.yaml
kubectl -n harbor rollout restart deploy/harbor-core deploy/harbor-jobservice
```

## 校验

```bash
# 结构与线上一致：仓库脱敏版和服务器原始版都应输出 30
grep -c '^kind:' rendered.yaml
grep -c '^kind:' /root/helm-snapshots/harbor/harbor-rendered.yaml

# 渲染结果除随机项外应无差异（必须用服务器上的未脱敏版做 diff，脱敏版必然全差）
helm template harbor ./harbor-1.19.4.tgz -n harbor -f values.yaml > /tmp/check.yaml
diff /root/helm-snapshots/harbor/harbor-rendered.yaml /tmp/check.yaml \
  | grep '^[<>]' | grep -vE 'secret|tls\.|CSRF_KEY|JOBSERVICE_SECRET|REGISTRY_HTTP_SECRET|REGISTRY_HTPASSWD'
```

## 相关

- 方法论与通用做法：[Helm release 反查与 chart 恢复](../../../docs/10-平台基础/kubernetes/06-排障/Helm-release反查与chart恢复.md)
- 脚本：[`scripts/helm/902-restore-chart.sh`](../../../scripts/helm/902-restore-chart.sh)
- 运维：[harbor-运维手册](../../../docs/30-交付流水线/harbor/10-运维/harbor-运维手册.md)
