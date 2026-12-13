---
title: rancher 对接
service: rancher
type: interop
env: [all]
version: 2.13.3
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/rancher/
---

# rancher 对接

## 1 我在链路里的位置

**L6 管理面，不承载业务流量。** 我通过 K8s API 管集群，用户通过 gateway 访问我。

```
用户 ──► rancher.corp.local（gateway，https 上游）──► rancher:443
                                                        ├── kube-apiserver（imported 集群）
                                                        ├── rancher-webhook（准入）
                                                        ├── fleet（GitOps 补充）
                                                        └── keycloak（可选 OIDC）
```

## 2 上下游

| 方向 | 对象 | 协议 / 端口 | 说明 |
|---|---|---|---|
| 上游 | kube-apiserver | 443 | 通过 cattle-system SA 管集群 |
| 上游 | keycloak | HTTPS | 可选，也可直连 LDAP |
| 下游 | 用户 | HTTPS 443（gateway 用 https 上游） | `proxy_ssl_server_name off` |
| 下游 | 集群内资源 | webhook 准入 | 挂了会「什么都创建不了」 |
| 被监控 | Prometheus | cattle 指标（部分） | — |

## 3 对接细节

| 项 | 值 | 说明 |
|---|---|---|
| 入口 | `https://rancher.corp.local` → `10.106.240.79:443` | **https 上游**，写 http 会 400/空白 |
| 组件 | `rancher` + `rancher-webhook` | webhook 是关键路径 |
| 存储 | 无 PVC（用 K8s 自身的 etcd 存 CRD） | — |
| chart | 2.13.3 | 与镜像版本对齐 |

**webhook 是关键路径**：`rancher-webhook` 挂了，所有 `cattle.io` 资源的创建都会被准入拒绝，现象是「界面上点什么都没反应/报 internal error」。这不是 Rancher UI 坏，是准入控制器不可用。

## 4 关键配置

```nginx
# gateway 侧唯一正确的写法（rancher 自身 443 自签）
proxy_pass https://$backend;
proxy_ssl_server_name off;      # 上游证书 CN 不匹配必须关
proxy_ssl_verify off;           # 自签
```

## 5 自检

```bash
# ① 服务活着
curl -sk -o /dev/null -w '%{http_code}\n' https://rancher.corp.local/ping
# 看到什么算成功：200

# ② 版本
curl -sk https://rancher.corp.local/ping | head -c 100
# 看到什么算成功：pong

# ③ webhook 在跑（关键）
kubectl -n cattle-system get deploy rancher-webhook
# 看到什么算成功：READY 1/1

# ④ webhook 配置没指向空服务
kubectl get validatingwebhookconfiguration rancher.cattle.io -o jsonpath='{.webhooks[0].clientConfig.service}'
# 看到什么算成功：name=rancher-webhook namespace=cattle-system

# ⑤ 集群在 Rancher 里是 Active
# UI → Cluster Management → 状态 Active；Unavailable 说明 Rancher 到 apiserver 的 token 失效
```

## 6 救命操作（webhook 挂了导致创建全失败）

```bash
# 临时解除准入（非常规操作，修完必须恢复）
kubectl delete validatingwebhookconfiguration rancher.cattle.io --ignore-not-found
kubectl delete mutatingwebhookconfiguration rancher.cattle.io --ignore-not-found
kubectl -n cattle-system rollout restart deploy/rancher-webhook
# 看到什么算成功：webhook Pod 起来后，重新 kubectl apply 一个测试 CR 能成功
```

## 7 相关

- [rancher 说明](../01-guide/rancher-说明.md)
- [Rancher 部署与汉化](../02-install/Rancher部署与汉化.md)
- [Rancher 使用手册](../06-runbook/Rancher使用手册.md)
- [kubernetes 对接](../../../10-平台基础/kubernetes/09-interop/kubernetes-对接.md)
- [入口与域名对接](../../../70-关联与对接/interop/07-config/入口与域名对接.md)
