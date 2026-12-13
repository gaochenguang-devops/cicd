---
title: harbor 对接
service: harbor
type: interop
env: [all]
version: 2.15.4
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/harbor/
---

# harbor 对接

## 1 我在链路里的位置

**L4 镜像的唯一来源。** 推的在流水线，拉的在 kubelet。

```
Jenkins ──push──► Harbor（core → registry → trivy 扫描）
                     │ pull（containerd，走 certs.d 里的自签 CA）
                     ▼
                  kubelet → Pod
                     ▲
ArgoCD ──只读引用──┘（ArgoCD 不推镜像，只改清单里的 tag）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 认证 | 断了会怎样 |
|---|---|---|---|---|
| 上游 | Jenkins | HTTPS 443 `/v2/` | robot 账号 | 推镜像 401 |
| 上游 | ArgoCD | 只引用 tag，不连 registry | — | — |
| 下游 | kubelet（全节点） | HTTPS 443 | imagePullSecret | `ImagePullBackOff` / `x509` |
| 下游 | Trivy | 内部任务 | — | 无扫描结果，门禁失效 |
| 被监控 | Prometheus | 未接（缺口） | — | 无容量趋势 |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 入口 | `https://harbor.corp.local` → `10.107.110.95:80` | 经 gateway |
| registry 主机名 | **`harbor.corp.local`** | 不是 `192.168.200.12:30090`（NodePort 已废） |
| 项目 | `apps` | maven-demo 在此 |
| 认证（CI） | robot 账号 | 不用 admin，可限权限与过期 |
| 认证（节点） | imagePullSecret | 每个业务 ns 一个 |
| 自签证书 | 节点需 `/etc/containerd/certs.d/harbor.corp.local/{ca.crt,hosts.toml}` | 少一个就 x509 |
| 存储 | registry 30Gi + db 5Gi + redis 2Gi + trivy 5Gi + joblog 2Gi | 全 Longhorn |
| 扫描 | 项目级 Trivy，可设阻断 HIGH/CRITICAL | 阻断会让流水线红，需明确策略 |

## 4 关键配置

```toml
# /etc/containerd/certs.d/harbor.corp.local/hosts.toml（每个节点都要）
server = "https://harbor.corp.local"
[host."https://harbor.corp.local"]
  capabilities = ["pull", "resolve"]
  ca = "/etc/containerd/certs.d/harbor.corp.local/ca.crt"
  # 自签妥协：若 ca 不对可临时 skip_verify = true
```

```bash
# 业务 ns 的拉取凭据
kubectl -n maven-gitops-test create secret docker-registry harbor-pull \
  --docker-server=harbor.corp.local \
  --docker-username='robot$jenkins' \
  --docker-password="$HARBOR_ROBOT_PULL_SECRET"
```

## 5 自检

```bash
# ① 健康
curl -sk -o /dev/null -w '%{http_code}\n' https://harbor.corp.local/api/v2.0/health
# 看到什么算成功：200

# ② 项目与镜像
curl -sk -u "robot\$jenkins:$HARBOR_ROBOT_SECRET" \
  'https://harbor.corp.local/api/v2.0/projects/apps/repositories?page_size=5'
# 看到什么算成功：返回仓库数组（maven-demo 在内）

# ③ 某个 tag 在不在
curl -sk -u "robot\$jenkins:$HARBOR_ROBOT_SECRET" \
  'https://harbor.corp.local/api/v2.0/projects/apps/repositories/maven-demo/artifacts?q=tags%3Dv1.2.6-c18fa270'
# 看到什么算成功：数组非空，含 "scan_overview"（说明扫过）

# ④ 节点能不能拉（在节点上）
crictl pull harbor.corp.local/apps/maven-demo:v1.2.6-c18fa270
# 看到什么算成功：Image is up to date / 拉取完成；x509 → certs.d 没配对

# ⑤ 谁在用这个镜像
kubectl get pod -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name} {.spec.containers[*].image}{"\n"}{end}' | grep harbor.corp.local
# 看到什么算成功：列出引用行
```

## 6 相关

- [harbor 说明](../01-guide/harbor-说明.md)
- [镜像与制品拉取](../08-design/镜像与制品拉取.md)
- [流水线与制品对接](../../../70-关联与对接/interop/07-config/流水线与制品对接.md)
- [jenkins 对接](../../jenkins/09-interop/jenkins-对接.md)
- [存储与备份对接](../../../70-关联与对接/interop/07-config/存储与备份对接.md)
