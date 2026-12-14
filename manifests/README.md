# manifests/ —— Kubernetes 清单树

所有**可直接 `kubectl apply` 的声明式清单**集中在这里，一个子目录对应一个产品/组件，与 `docs/` 的域划分同名，便于两边对照。

## 1. 边界

| 问题 | 答案 |
|---|---|
| 什么进这里 | 能用 `kubectl apply -f` 直接落地的 YAML：Deployment、Service、ConfigMap、Secret 模板、CRD、RBAC |
| 什么不进这里 | Helm chart（在 `pipeline/jenkins/*/chart` 或 GitLab 的 chart 仓）、业务源码（`apps/`）、脚本（`scripts/`） |
| 谁在用 | `scripts/` 下的部署脚本（68 处 `manifests/<产品>` 引用）、以及手工排障时的 `kubectl apply` |
| 改了怎么生效 | 单产品：`kubectl apply -f manifests/<产品>/`；网关另有专用流程，见下 |

## 2. 目录

| 目录 | 文件 | 内容 |
|---|---|---|
| `gateway/` | 4 | 入口层：namespace+host-endpoints、**20-nginx-config（派生文件）**、deployment+service、CoreDNS corp 区 |
| `monitoring/` | 34 | Prometheus、Alertmanager、Grafana、Thanos、规则与看板 ConfigMap |
| `jenkins/` | 13 | JCasC 配置（`casc/`）、RBAC、部署清单 |
| `istio/` | 12 | istiod、ingressgateway、Kiali、注入与 mTLS 策略 |
| `kustomize/` | 9 | Kustomize base + dev/test/staging/prod overlays + Argo Rollouts 灰度实验（**未用于当前生产**） |
| `elk/` | 5 | ES、Kibana、Logstash、Filebeat |
| `argocd/` | 5 | 命名空间、AppProject、ApplicationSet、RBAC、Application |
| `argocd-zh/` | 3 | ArgoCD 中文界面（`zh-cn.js` 注入） |
| `hpa/` | 3 | HPA 演示与 maven-demo 的 HPA |
| `tracing/` | 3 | OTel Collector、Jaeger |
| `openproject/` | 3 | OpenProject web/worker/cron |
| `artifactory/` `keycloak/` `nexus/` `sonar/` | 2 各 | 各产品主体清单 |
| `harbor/` `infra/` `otel-sidecar/` | 1 各 | 最小部署集 / 基础设施 / sidecar 注入模板 |
| `_archive/` | 16 | **已下线对象的历史清单**（podinfo、webapp、demo-app、Argo Rollouts），只供查阅，不要 apply |

顶层另有 4 个单文件：`argocd-install.yaml`、`calico.yaml`、`gitlab.rb`、`kubeadm-config.yaml`——一次性安装素材。

## 3. 两条硬规矩

**① 网关配置只有一个手改源。** `gateway/nginx.conf`（在仓库根的 `gateway/` 目录，不在本目录）是唯一可手改的源；本目录的 `gateway/20-nginx-config.yaml` 是**派生文件**，由 `scripts/gateway/448-gen-configmap.sh` 生成，禁止手改。改配置的链路是：

```bash
# 改仓库根 gateway/nginx.conf → 生成 ConfigMap → 校验 → 滚动重启
bash scripts/gateway/448-gen-configmap.sh
bash scripts/gateway/421-gateway-deploy.sh
```

**② `_archive/` 里的东西不要 apply。** 那些命名空间在集群里已经不存在（2026-12 核实），留着只为追溯当时的清单长什么样。

## 4. 和相邻目录的分工

- `gateway/`（仓库根）：网关的**源**与发布脚本（nginx.conf、apply.sh、drift-check.sh、回归基线 tsv）
- `manifests/kustomize/`：另一种「按环境叠加 patch」的清单组织方式，实验性质，当前生产走 Helm + ArgoCD。
  ⚠️ 注意 `argocd/20-applicationset.yaml` 里写的 `path: deploy/overlays/{{.env}}` 指的是 **GitLab 上 `root/cicd-demo.git` 仓库**的目录，不是本仓库的路径；本目录只是那份清单的本地副本，改名不影响同步。
- `pipeline/jenkins/*/chart`：应用自己的 Helm chart，不放这里
