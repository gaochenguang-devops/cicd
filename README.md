# 单节点云原生 CI/CD 与可观测平台

一台 Rocky Linux 单机上的完整云原生平台：kubeadm 拉起 Kubernetes v1.32，其上叠 **CI/CD（GitLab + Jenkins + Harbor + SonarQube + Artifactory + Nexus + ArgoCD + Argo Rollouts）、身份基座（OpenLDAP + Keycloak）、可观测（Prometheus + Thanos + Loki + Tempo + Jaeger + OTel + Grafana）、服务网格（Istio）、入口与证书（MetalLB + nginx 网关 + ingress-nginx + cert-manager）、存储（Longhorn）、集群管理（Rancher）**，以及一套三语言微服务用于端到端验证。

本文件是**现状总览**，所有数字均为 2026-12-10 现场实测（`kubectl` / `curl` / API 查询），不是设计目标。目录与文档索引覆盖仓库全量内容。逐篇操作手册见 [`docs/README.md`](docs/README.md)。

> 仓库可作为公开文档仓：所有口令、密钥、Token、机器人地址已外部化到 `.env`（不入库），仓库内只保留变量名。详见 [6. 凭据与安全](#6-凭据与安全)。

---

## 目录

1. [现状快照](#1-现状快照)
2. [快速开始](#2-快速开始)
3. [架构](#3-架构)
4. [入口与端口](#4-入口与端口)
5. [账号与权限](#5-账号与权限)
6. [凭据与安全](#6-凭据与安全)
7. [仓库结构与索引](#7-仓库结构与索引)
8. [日常运维](#8-日常运维)
9. [容量与资源](#9-容量与资源)
10. [版本矩阵](#10-版本矩阵)
11. [已知缺口](#11-已知缺口)
12. [使用约束与坑位](#12-使用约束与坑位)

---

## 1. 现状快照

### 1.1 规模

| 维度 | 实测值 |
| --- | --- |
| 节点 | 1 台，`pxe-boot-test-1` / `192.168.200.12`，16 核 / 31 GiB / Rocky Linux 10.2（内核 6.12） |
| Kubernetes | v1.32.13，containerd v2.4.2，Calico v3.32.3，单节点（控制面 + 全部负载同机） |
| 命名空间 | 49 个（29 个有负载，其余为 Cattle 占位与空壳） |
| Pod | **104 个**，全部 Running；可分配上限 110 → 密度 96% |
| CPU 请求 / 限制 | 7.81 核（48%） / 48.3 核（301%，可超卖） |
| 内存请求 / 限制 | 14.3 GiB（45%） / 47.1 GiB（150%） |
| 入口域名 | **18 个** `*.corp.local` 经 nginx 网关（VIP `192.168.200.210`），其中 16 个正常、2 个 502 |
| 镜像仓库 | Harbor `library` 34 个仓库、`trivy` 2 个；另有 Artifactory / Nexus 存制品与依赖 |
| Git 仓库 | GitLab 4 个项目 / 16 个账号 |
| 账号目录 | OpenLDAP 12 个人员条目（10 个 `uid=` + 2 个 `cn=`）、5 个组 |
| 监控 | **39 个抓取目标（22 个 job），全部 up**；**12 组 69 条告警规则**；**13 张 Grafana 看板**；5 条告警在 firing |
| 日志 / 链路 | Loki 索引 **30 个命名空间**；Tempo 有真实 trace（`order-service`）；Jaeger UI 在线 |
| 存储 | 17 个 PVC：16 个手工 static PV + 1 个 Longhorn 动态卷 |

### 1.2 已落地的能力（不是规划）

- **两套 CI 并行**：GitLab CI（4 stage 定义与 Runner 保留，回写 `deploy` 分支的主链路运行态已下线）与 Jenkins 8 阶段（Maven 打包 → Kaniko 构建 → 制品 → Helm 部署），后者是当前主力。
- **多环境部署实证**：`prod-app`（2 副本，`1.0.66`）、`test-app`（`1.0.66`）、`maven-gitops-dev` / `maven-gitops-test`（`1.0.66`）、`dev-app`（`1.0.64` + `maven-demo-v2` `1.0.65` 做 Istio 灰度对）。
- **GitOps 双应用**：ArgoCD `maven-helm-dev` / `maven-helm-test` 指向 `helm/maven-demo`，状态 `Synced + Healthy`。
- **全链路观测**：指标（Prometheus + Thanos 长期存储）、日志（Loki）、链路（Tempo + Jaeger + OTel Collector）、看板（13 张，含自建首页与业务 RED）、告警（69 条规则 + 4 个 receiver）。
- **服务网格**：Istio 1.31.5（istiod + ingressgateway），`dev-app` / `otel-demo` / `staging-app` 三个命名空间已开启 sidecar 注入，mTLS 与流量治理已验证。
- **统一入口**：内部 CA 签发的通配符证书（`*.corp.local`，2029-03 到期），MetalLB L2 提供 3 个 VIP。

---

## 2. 快速开始

### 2.1 客户端准备（一次性）

1. **hosts**：18 个域名指向 VIP `192.168.200.210`（Windows：`C:\Windows\System32\drivers\etc\hosts`）。
2. **信任内部 CA**：导入仓库根目录的 `corp-ca.crt`（`CORP Internal CA`）。
3. 浏览器访问 `https://gitlab.corp.local`，点「Keycloak 统一登录」。

完整步骤（Windows 证书导入、Host 头校验、421 排障）见 [`docs/01-入口与网络/访问层与证书.md`](docs/01-入口与网络/访问层与证书.md) 第 7 节。

### 2.2 本机跑命令

```powershell
# 依赖：Python 3 + paramiko；凭据全部从 .env 读（无默认口令）
cp .env.example .env        # 填真实值；.env 已被 .gitignore 忽略

python scripts\tools\ssh_exec.py --ping                        # 连通性
python scripts\tools\ssh_exec.py "kubectl get nodes; kubectl get pods -A | tail -5"
python scripts\tools\ssh_exec.py --script scripts\gateway\422-verify-routes.sh --timeout 180
```

- `--script` 执行的脚本里若有 `__VAR__` 占位，`ssh_exec.py` 会**先按 `.env` 渲染再上传**，不需要手工替换。
- 其它脚本单独渲染：`python scripts\secrets\render.py <脚本> --out rendered\x.sh`。

### 2.3 三条最常用的健康检查

```powershell
# 入口：域名状态码 + 证书链 + 301 + 421
python scripts\tools\ssh_exec.py --script scripts\gateway\422-verify-routes.sh --timeout 180

# 监控：target / 规则 / 看板 / 黑盒探测
python scripts\tools\ssh_exec.py "curl -s localhost:30097/api/v1/targets | head -c 300"

# 全链路（下单产生真实 trace）
python scripts\tools\ssh_exec.py "curl -s -X POST -H 'Content-Type: application/json' -d '{\"user_id\":\"u1\",\"sku\":\"SKU-B200\",\"quantity\":1,\"price\":199}' http://127.0.0.1:30081/api/checkout"
```

---

## 3. 架构

### 3.1 分层

```
┌──────────────────── 账号基座（一套账号登所有系统）────────────────────┐
│  OpenLDAP :389（podman，dc=corp,dc=local，12 人 / 5 组）               │
│      │ 只读联邦（READ_ONLY）                          │ 直连（OSS 无 OIDC）│
│      ▼                                               ▼                │
│  Keycloak 26.6（realm corp，LDAP User Storage）   Artifactory 7.104.7  │
│      │  OIDC：gitlab / jenkins / harbor / sonarqube / argocd-dex       │
│      │  （phpLDAPadmin :8090 挂在 LDAP 一侧，仅用于网页管账号）          │
└───────────────────────────────────────────────────────────────────────┘
        │                │                │                │
        ▼                ▼                ▼                ▼
   GitLab :80      Jenkins :30088   Harbor :30090   SonarQube :30091
        │                │                │
        │                │  8 阶段：Maven → Kaniko → 制品 → Helm
        │                ├──► Artifactory（jar + sha256 + build-info）
        │                ├──► Nexus（Maven 依赖）
        │                └──► Helm → dev-app / test-app / prod-app
        │                                  ▲
        └── 4 stage ──► deploy 分支 ──► ArgoCD ──► maven-gitops-dev/test（Helm）
                                          │
                                          └── Argo Rollouts（灰度 CRD 已装，当前无 Rollout 实例）

┌──────────── 观测面 ────────────┐   ┌──────── 入口面 ────────┐
│ Prometheus → Thanos(MinIO)     │   │ MetalLB VIP 池          │
│ Loki（日志）Tempo/Jaeger（链路）│   │  .200 istio-ingress     │
│ OTel Collector（DaemonSet）     │   │  .201 ingress-nginx     │
│ Grafana（13 看板，5 全局变量）   │   │  .210 nginx 网关（主入口）│
│ Alertmanager → aiops/钉钉/微信  │   │ cert-manager + 内部 CA   │
└────────────────────────────────┘   └────────────────────────┘
```

一句话概括：

- **OpenLDAP 是唯一账号源**，Keycloak 只做「联邦 + 发牌」，业务系统不各自建号；
- **GitLab 是源码与流水线定义的中心**，**Jenkins 是当前真实在跑的构建执行者**；
- **Harbor 存镜像、Artifactory 存交付制品、Nexus 存 Maven 依赖**，三者职责不重叠；
- **Sonar 是上线前的闸门**，ArgoCD 与 Helm 是两种上线方式，都只认 Git；
- **Prometheus 是唯一指标入口**，Loki/Tempo 只承载日志与链路，Grafana 是唯一看板出口。

### 3.2 部署形态（谁在 K8s，谁在宿主机）

| 组件 | 部署方式 | 入口 | 副本 |
| --- | --- | --- | --- |
| Kubernetes v1.32.13 | kubeadm 单节点，containerd 2.4.2，Calico 3.32.3 | `:6443` | 1 node |
| GitLab CE 19.6.1 | 宿主机 RPM（omnibus，自带 nginx/PG/Redis/Gitaly） | `:80` | — |
| GitLab Runner 19.6.1 | 宿主机 systemd（shell executor + podman，`concurrency=1`） | — | 1 |
| OpenLDAP 1.5.0 | podman 容器 + systemd | `:389` | 1 |
| phpLDAPadmin 0.9.0 | podman 容器 + systemd | `:8090` | 1 |
| Harbor v2.15.4 | K8s `ns harbor`（Helm） | NodePort `30090` | core/jobservice/nginx/portal/registry/trivy/db/redis = 8 |
| ArgoCD v3.6.6 | K8s `ns argocd` | NodePort `30080` / `30082`（中文代理） | 7 Deployment + redis |
| Argo Rollouts v1.8.1 | K8s `ns argo-rollouts` | — | 1 |
| Keycloak 26.6 | K8s `ns keycloak` | NodePort `30087` | keycloak + db = 2 |
| Jenkins 2.592（jdk25 周版） | K8s `ns jenkins`（JCasC） | NodePort `30088` / `30089` | 1 |
| SonarQube 10.7-community | K8s `ns sonar` | NodePort `30091` | sonarqube + db = 2 |
| JFrog Artifactory OSS 7.104.7 | K8s `ns artifactory` | NodePort `30092` / `30100` | artifactory + db = 2 |
| Sonatype Nexus 3 | K8s `ns nexus` | 经网关 `nexus.corp.local` | 1 |
| OpenProject 15 | K8s `ns openproject` | 经网关 `openproject.corp.local` | web/worker/cron/cache/db = 5 |
| podinfo / webapp | **已下线**（命名空间保留为空壳，网关路由仍在 → 502） | `podinfo.corp.local` / `webapp.corp.local` | 0 |
| maven-demo | K8s `ns dev-app` / `test-app` / `prod-app` | 经 Istio ingressgateway + NodePort | 1 / 1 / 2 |
| otel-demo | K8s `ns otel-demo` | NodePort `30081` | api-gateway/order/payment/redis = 4 |
| MetalLB v0.14.9 | K8s `ns metallb-system` | VIP 池 `192.168.200.200-215` | controller + speaker = 2 |
| gateway（nginx 1.27） | K8s `ns gateway` | VIP `:80/443` | 2 |
| ingress-nginx v1.15.1 | K8s `ns ingress-nginx` | VIP `192.168.200.201` | 1 |
| cert-manager v1.21.3 | K8s `ns cert-manager` | — | 3 |
| Istio 1.31.5 | K8s `ns istio-system` | VIP `192.168.200.200` | istiod + ingressgateway = 2 |
| Longhorn v1.12.2 | K8s `ns longhorn-system` | `longhorn.corp.local`（经 ingress-nginx） | 19 个 Pod |
| Rancher v2.13.3 | K8s `ns cattle-*`（含 Fleet / Turtles / CAPI） | NodePort `32118`、`rancher.corp.local` | 8 个 Pod |
| Prometheus / Alertmanager / Grafana | K8s `ns monitoring` | 经网关（Basic Auth） | 15 个 Pod |
| Thanos（query/store/compactor + MinIO） | K8s `ns monitoring` | `thanos.corp.local`、NodePort `30097` | 4 |
| Loki 3.2.1 / Tempo 2.6.1 | K8s `ns monitoring` | ClusterIP `:3100` / `:3200` | 各 1 |
| Jaeger | K8s `ns tracing` | `jaeger.corp.local`、NodePort `30686` | 1 |
| OTel Collector 0.160.0 | K8s `ns monitoring`（DaemonSet） | `:4317/4318` | 1 |
| metrics-server v0.7.2 | K8s `ns kube-system` | ClusterIP | 1 |

### 3.3 四条链路

**A. Jenkins 发版链路（当前主力，实测到 `1.0.66-<sha12>`）**

1. GitLab `push` / `tag push` 通过 webhook 触发 `maven-demo-pipeline`；
2. 共享库 `platform-lib` 执行 Sonar 门禁（`waitForQualityGate`）；
3. `mvn package` 产出 jar，`apache-maven` 缓存走 PVC；
4. **Kaniko** 按仓库内 `Dockerfile` 构建，推 `harbor.corp.local/apps/maven-demo:1.0.<build>-<sha12>`；
5. jar + sha256 + build-info 推 Artifactory，读回校验；
6. Helm 部署：`dev` / `test` 分支直发对应环境，`main` 与 `tag` 先过生产审批（邮件 + Jenkins 原生审批页，限 `platform-admins`）再发 `prod-app`；
7. 部署后校验副本数与 `/healthz`，失败自动回滚。

Jenkins 当前 4 个 job：`maven-demo-pipeline`（构建号已到 66）、`maven-sonar-gate`、`nexus-publish-test`、`op-notify-test3`。

**A2. GitLab CI 链路（代码与 Runner 就绪，运行态已下线）**

`push main` → `quality-gate` → `build-image`（podman → Harbor）→ `artifact-publish`（Artifactory）→ `update-manifest`（回写 `deploy` 分支）→ ArgoCD 同步。`root/podinfo` 的 `deploy` 分支仍在，Runner 仍注册为 `podinfo-shell-podman`；但 `ns podinfo` / `ns webapp` 已无工作负载，ArgoCD 也没有对应 Application，**这条链路当前不产生部署**。恢复方法见 [`docs/02-流水线与交付/CI-CD流水线.md`](docs/02-流水线与交付/CI-CD流水线.md)。

**B. GitOps 链路（ArgoCD，2 个应用在管）**

| Application | 源 | 目标命名空间 | 状态 |
| --- | --- | --- | --- |
| `maven-helm-dev` | `demo-maven` → `helm/maven-demo` | `maven-gitops-dev` | Synced / Healthy |
| `maven-helm-test` | `demo-maven` → `helm/maven-demo` | `maven-gitops-test` | Synced / Healthy |

`repo-overlay/` 另有 `.gitlab-ci.yml` 与 kustomize overlay（`deploy/overlays/{dev,test,staging,prod}`，`prod` 带 `analysis.yaml`），是 Podinfo 链路的遗留资产与灰度参考。

**C. 登录链路**

```
浏览器 → 各系统「统一登录 / Keycloak」按钮
       → Keycloak :30087/realms/corp（密码校验回源 LDAP，READ_ONLY）
       → 回调各系统 → token 带 groups → 各系统按组授权
```

Artifactory 例外：UI 直接 LDAP bind（OSS 版无 OIDC）。

**D. 观测链路（真实在跑）**

```
otel-demo（Go/Java/Python）──OTLP──► OTel Collector（DaemonSet）
      │                                    │
      │                                    ├─► Tempo :3200（trace，Grafana 数据源 tempo-main）
      │                                    └─► Prometheus（remote-write receiver 已开）
      └─ stdout ──► Loki :3100（30 个命名空间有日志，OTel 语义标签）
Jaeger :16686 独立接收 trace，与 Tempo 并存用于对照
```

下单接口实测返回带 `trace_id`、`elapsed_ms=58`，说明从 api-gateway → order → payment 的跨服务链路是通的。

---

## 4. 入口与端口

### 4.1 统一 HTTPS 入口（日常走这里）

入口 = MetalLB VIP `192.168.200.210` + `ns gateway` nginx + 内部 CA 通配符证书（`CN=gateway.corp.local`，SAN 含 `*.corp.local` 与 10 个显式域名，2029-03-01 到期）。路由由 ConfigMap `gateway/gateway-nginx-conf` 的 `set $backend <ClusterIP>` 静态指定（不用 DNS，避开宿主代理污染）。

| 系统 | 域名 | 后端 | 实测 |
| --- | --- | --- | --- |
| GitLab | `gitlab.corp.local` | 宿主 `192.168.200.12:80` | 200 |
| Jenkins | `jenkins.corp.local` | `jenkins:80` → 8080 | 403（未登录，正常） |
| Harbor | `harbor.corp.local` | `harbor:80` → 8080 | 200 |
| SonarQube | `sonar.corp.local` | `sonarqube:9000` | 200 |
| Artifactory | `artifactory.corp.local` | `artifactory-router:8082` | 200 |
| ArgoCD | `argocd.corp.local` | `argocd-server:80` | 200 |
| Keycloak | `keycloak.corp.local` | `keycloak:80` → 8080 | 200 |
| phpLDAPadmin | `ldapadmin.corp.local` | 宿主 `:8090` | 200 |
| OpenProject | `openproject.corp.local` | `openproject-web:80` → 8080 | 200 |
| Nexus | `nexus.corp.local` | `nexus:8081` | 200 |
| Rancher | `rancher.corp.local` | `rancher:443`（https，`proxy_ssl_server_name on`） | 200 |
| Jaeger | `jaeger.corp.local` | `jaeger.tracing:16686` | 200 |
| Prometheus | `prometheus.corp.local` | `prometheus:9090` | 401（Basic Auth `monitoring`） |
| Alertmanager | `alertmanager.corp.local` | `alertmanager:9093` | 401（同上） |
| Thanos | `thanos.corp.local` | `thanos-query:10902` | 401（同上） |
| Grafana | `grafana.corp.local` | `grafana:3000` | 200（不叠 Basic，Grafana 自身登录） |
| podinfo | `podinfo.corp.local` | `podinfo:80`（**Service 已不存在**） | **502** |
| webapp | `webapp.corp.local` | `frontend:80`（**Service 已不存在**） | **502** |

`longhorn.corp.local` 不走 nginx 网关，走 ingress-nginx（VIP `192.168.200.201`）：`curl -H "Host: longhorn.corp.local" http://192.168.200.210/` 会得到 421，这是预期的——421 只代表「该 Host 不属于这个网关」，不代表服务不可用。

> **仓库与集群存在漂移**：`manifests/gateway/20-nginx-config.yaml` 只写到 `grafana.corp.local`（14 段），集群 CM 已多出 `openproject` / `nexus` / `rancher` / `jaeger` 4 段，是加组件时直接改集群 CM、没回写仓库造成的。改网关前先 `kubectl -n gateway get cm gateway-nginx-conf -o yaml` 对齐，不要直接 apply 仓库文件。

### 4.2 NodePort 应急通道

| 端口 | 服务 | 命名空间 |
| --- | --- | --- |
| 30080 / 31273 | ArgoCD HTTP / HTTPS | `argocd` |
| 30082 | ArgoCD 中文代理 | `argocd` |
| 30087 | Keycloak | `keycloak` |
| 30088 / 30089 | Jenkins Web / JNLP agent | `jenkins` |
| 30090 | Harbor | `harbor` |
| 30091 | SonarQube | `sonar` |
| 30092 / 30100 | Artifactory / artifactory-router | `artifactory` |
| 30097 / 31207 | Thanos query（HTTP / gRPC） | `monitoring` |
| 30081 | otel-demo api-gateway | `otel-demo` |
| 30881 | Nexus 8081 | `nexus` |
| 30686 | Jaeger UI | `tracing` |
| 32118 | Rancher 443 | `cattle-system` |
| 30780 / 30443 / 31972 | ingress-nginx 80 / 443 / metrics | `ingress-nginx` |
| 31738 / 32092 | Istio ingressgateway 80 / 443 | `istio-system` |
| 31843 / 32636 | gateway 80 / 443 | `gateway` |

### 4.3 宿主端口与 VIP

| 端口 / 地址 | 服务 | 说明 |
| --- | --- | --- |
| 22 | sshd | 运维入口（`ssh_exec.py`） |
| 80 | GitLab（内置 nginx） | Web、Git over HTTP、OIDC 回调 |
| 389 | OpenLDAP | Keycloak / Artifactory / 运维 |
| 8090 | phpLDAPadmin | 网页管账号 |
| 6443 | kube-apiserver | kubectl |
| 8095 | AI 研判网关（`aiops-gateway`） | **当前无监听**，见 [11. 已知缺口](#11-已知缺口) |
| .200 | MetalLB → istio-ingressgateway | 服务网格入口 |
| .201 | MetalLB → ingress-nginx | Ingress 类入口（Longhorn） |
| .210 | MetalLB → gateway | **主入口，18 个域名** |

---

## 5. 账号与权限

OpenLDAP（`dc=corp,dc=local`）是唯一账号源：`ou=people` 下 12 个条目（10 个标准 `uid=` + 2 个历史 `cn=` 条目），`ou=groups` 5 个组（`platform-admins` / `devops` / `developers` / `qa` / `users`），用 `groupOfNames`。Keycloak 把它挂成 **User Storage（READ_ONLY）**，自己不存密码，`groups` client scope 把组写进 token。

| 账号 | 组 | Harbor（`library`） | GitLab | ArgoCD | Sonar | Artifactory |
| --- | --- | --- | --- | --- | --- | --- |
| lead01 | platform-admins | 系统管理员 | 实例管理员 + maintainer | admin | admin | LDAP 可登录 |
| ops01 / ops02 | devops | maintainer | maintainer | admin | admin | LDAP 可登录 |
| dev01 ~ dev05 | developers | developer | developer | readonly | scan | LDAP 可登录 |
| qa01 / qa02 | qa | guest | reporter | readonly | scan | LDAP 可登录 |

登录入口：GitLab 点「Keycloak 统一登录」；ArgoCD 点 **LOG IN VIA DEX**（用户名填 `uid`）；Sonar 点「Log in with Keycloak」；Harbor 点「OIDC」；Rancher / OpenProject 经 Keycloak 或本地账号。

GitLab 侧另有 16 个本地账号（`root`、`lead01`、`lead02`、`ops01/02`、`dev01-05`、`qa01/02`、`gaochenguang`、`gaofei`、`GitLabDuo`、`ghost`），其中 `gaochenguang` / `gaofei` 未进 LDAP，属本地运维号。

新建权限组 / 分区：网页模板 `Corp: Permission Group` / `Generic: Organisational Unit`，或 `scripts/ldap/ldap-add-group.sh`、`ldap-add-ou.sh`。新组默认零权限，需在 GitLab、Harbor 项目成员、ArgoCD `policy.csv`、Sonar 组授权四处登记。

逐步操作见 [`LDAP新增用户手册.md`](docs/03-身份与账号/LDAP新增用户手册.md)，机制与权限矩阵见 [`OpenLDAP目录.md`](docs/03-身份与账号/OpenLDAP目录.md)。

---

## 6. 凭据与安全

### 6.1 `.env` 是唯一真实值来源（不入库）

| 载体 | 写法 | 怎么变回真实值 |
| --- | --- | --- |
| 本 README / `docs/*.md` | `${HARBOR_ADMIN_PASS}` | `set -a; source .env; set +a`（或 PowerShell 逐行导入） |
| `manifests/*.yaml` | `${...}` | `envsubst`，或 `python scripts/secrets/render.py xx.yaml --out rendered/xx.yaml` |
| `scripts/**/*.sh` | `__HARBOR_ADMIN_PASS__` | `python scripts/secrets/render.py xx.sh --out rendered/x.sh`（Windows/Linux 通用；Linux 也可 `render.sh`） |

```powershell
cp .env.example .env        # 填真实值；.env 已被 .gitignore 忽略
python scripts\secrets\render.py --check --quiet     # 校验占位符是否都能解析
python scripts\secrets\scan.py                        # 泄露扫描：SECRET 应为 0 处
```

- **`scripts/tools/ssh_exec.py` 自动渲染**：`--script` / `--file` / 命令行里的 `__VAR__` 上传前替换，SSH 口令也从 `.env` 读。
- **守卫钩子**（装一次，之后 git 自动查）：
  ```powershell
  pwsh scripts\secrets\install-hooks.ps1     # Windows（含 BOM，PS 5.1 也能跑）
  bash scripts\secrets\install-hooks.sh      # Linux / Git Bash
  ```
  `pre-commit` 挡 `.env` 与暂存内容里的明文凭据；`pre-push` 扫全部提交历史。
- **出公开仓前先生成匿名副本**（原仓库零改动）：
  `python scripts\secrets\scan.py --anonymize --outdir ..\cicd-public`（IP→`198.51.100.0/24`、`*.corp.local`→`*.example.com`、robot/账号名→通用名）。

审计结论与处置记录见 [`凭据与泄露审计.md`](docs/06-安全与发布/凭据与泄露审计.md)。

### 6.2 凭据变量清单（真实值只在 `.env`）

| 用途 | 账号 / 键 | 变量 |
| --- | --- | --- |
| 宿主 SSH | `root@192.168.200.12:22` | `SSH_ROOT_PASS` |
| GitLab | `root` | `GITLAB_ROOT_PASS` |
| GitLab PAT（ArgoCD 读仓、Jenkins 推送） | `root` | `GITLAB_PAT` |
| Harbor | `admin` | `HARBOR_ADMIN_PASS` |
| Harbor 推送（GitLab CI） | `robot$apps+ci-builder` | `HARBOR_ROBOT_CI_SECRET` |
| Harbor 推送（Jenkins） | `robot$apps+jenkins-ci` | `HARBOR_ROBOT_JENKINS_SECRET` |
| Harbor 只读（library 基础镜像） | `robot$library+jenkins-lib-pull` | `HARBOR_ROBOT_LIB_SECRET` |
| SonarQube | `sonaradmin` / CI 令牌 | `SONAR_ADMIN_PASS` / `SONAR_CI_TOKEN` |
| Artifactory | `admin` | `ARTIFACTORY_ADMIN_PASS` |
| Jenkins 应急 | `breakglass` | `JENKINS_BREAKGLASS_PASS` |
| Keycloak | `admin`（master） | `KEYCLOAK_ADMIN_PASS` |
| Grafana | `admin` | `GRAFANA_ADMIN_PASS` |
| OpenLDAP | `cn=admin,dc=corp,dc=local` / 用户初始口令 | `LDAP_ADMIN_PASS` / `LDAP_USER_INIT_PASS` |
| 网关 Basic Auth（Prometheus / Alertmanager / Thanos） | `monitoring` | `GATEWAY_BASIC_PASS` |
| ArgoCD | `admin` | `ARGOCD_ADMIN_PASS` |
| OIDC client secret | GitLab / Jenkins / Harbor / ArgoCD-Dex / Sonar / OpenProject / cli-test | `*_OIDC_SECRET` |
| 组件数据库口令 | Keycloak / Sonar / Artifactory / OpenProject | `*_DB_PASS` |
| 钉钉告警机器人（加签） | webhook + 密钥 | `DINGTALK_WEBHOOK_URL` / `DINGTALK_SECRET` |
| 告警邮件 | SMTP 账号 | `SMTP_AUTH_PASSWORD` |
| 企业微信 | webhook | `WECHAT_WEBHOOK_URL` |

### 6.3 改口令时必须同步的位置

| 改什么 | 必须同步 |
| --- | --- |
| Harbor admin 口令 | 无（CI 用 robot 账号） |
| Sonar 令牌 | GitLab 变量 `SONAR_TOKEN` + Jenkins 凭据 `sonar-token` |
| GitLab PAT | GitLab 变量 `GITLAB_PAT` + Jenkins 凭据 `gitlab-pat` + ArgoCD repo 凭据（`repo-demo-maven` / `repo-podinfo` / `gitlab-repo-creds`） |
| Grafana admin | Secret `monitoring/grafana-admin` → `kubectl -n monitoring rollout restart deploy/grafana`（env 注入，改完必须重启） |
| 网关 Basic Auth | 改 `ns gateway` 的 `gateway-basic-auth` → `rollout restart deploy/gateway` |
| LDAP admin 口令 | `ns keycloak` 的 LDAP 联邦凭据 + Artifactory LDAP 配置 + `scripts/ldap/*` 的 `.env` |

完整台账（三处凭据全量审计、待收敛动作、轮换 SOP）见 [`CI凭据治理.md`](docs/02-流水线与交付/CI凭据治理.md)。

---

## 7. 仓库结构与索引

### 7.1 目录

```
cicd/
├── README.md                       # 本文件：现状总览（全量索引入口）
├── .env / .env.example             # 真实凭据（忽略） / 模板（入库）
├── .gitignore
├── .githooks/                      # pre-commit / pre-push 守卫
├── corp-ca.crt                     # 内部 CA 公钥证书（非私钥）
├── docs/                           # 47 篇正文 + 索引，按 8 类组织
│   ├── README.md                   # 文档索引 + 阅读顺序 + 维护约定
│   ├── 01-入口与网络/ 02-流水线与交付/ 03-身份与账号/ 04-可观测与告警/
│   ├── 05-组件与测试/ 06-安全与发布/ 07-mysql/ 08-服务网格/
├── manifests/                      # 104 个 K8s 清单（见 7.3）
├── apps/                           # otel-demo 三语言微服务源码
│   └── otel-demo/{api-gateway,order-service,payment-service,loadgen,k8s}/
├── scripts/                        # 471 个脚本，28 个分组（见 7.4）
├── jenkins-pipeline/               # demo-maven / hello-nexus / shared-library
├── repo-overlay/                   # GitLab 侧 .gitlab-ci.yml、sonar-project.properties
└── deploy/                         # kustomize base + overlays{dev,test,staging,prod}
```

### 7.2 文档索引（47 篇）

| 分类 | 文档 | 一句话 |
| --- | --- | --- |
| 索引 | [`docs/README.md`](docs/README.md) | 8 类分类、阅读顺序、维护约定、审计记录 |
| 01 入口与网络 | [`访问层与证书.md`](docs/01-入口与网络/访问层与证书.md) | VIP + 内部 CA + nginx 网关，域名路由与客户端接入 |
| 01 入口与网络 | [`CI-CD网络流量.md`](docs/01-入口与网络/CI-CD网络流量.md) | 一次 push 的 9 步链路与四层网络走向，排障五步 |
| 01 入口与网络 | [`生产架构与改造路线.md`](docs/01-入口与网络/生产架构与改造路线.md) | 现状与生产态差距、组合原则、P0~P3 路线与执行记录 |
| 02 流水线与交付 | [`CI-CD流水线.md`](docs/02-流水线与交付/CI-CD流水线.md) | 4 个 stage 每一跳做什么、清单与踩坑 |
| 02 流水线与交付 | [`GitOps与ArgoCD.md`](docs/02-流水线与交付/GitOps与ArgoCD.md) | `main`/`deploy` 分支模型、门禁、并发保护、回滚 |
| 02 流水线与交付 | [`ArgoCD Helm部署.md`](docs/02-流水线与交付/ArgoCD%20Helm部署.md) | Helm 化 Application、values 分层与同步策略 |
| 02 流水线与交付 | [`ArgoCD 版本升级.md`](docs/02-流水线与交付/ArgoCD%20版本升级.md) | v3.5→v3.6 升级路径、CRD 兼容与回滚 |
| 02 流水线与交付 | [`部署与回滚.md`](docs/02-流水线与交付/部署与回滚.md) | 从裸机到 GitLab×ArgoCD 跑通的全记录、拓扑与容量 |
| 02 流水线与交付 | [`Jenkins部署.md`](docs/02-流水线与交付/Jenkins部署.md) | Jenkins 部署、JCasC、OIDC 安全域、权限矩阵 |
| 02 流水线与交付 | [`Jenkins流水线.md`](docs/02-流水线与交付/Jenkins流水线.md) | Pipeline + Shared Library、stage 划分、构建排障表 |
| 02 流水线与交付 | [`Jenkins主导CI-CD方案.md`](docs/02-流水线与交付/Jenkins主导CI-CD方案.md) | 以 Jenkins 为唯一构建出口的完整方案与取舍 |
| 02 流水线与交付 | [`Jenkins集成SonarQube.md`](docs/02-流水线与交付/Jenkins集成SonarQube.md) | 插件级接入：JCasC 声明 → webhook 回调 → 质量门禁阻断 |
| 02 流水线与交付 | [`Helm部署与八阶段流水线.md`](docs/02-流水线与交付/Helm部署与八阶段流水线.md) | Helm chart 结构、8 阶段流水线、环境分层与审批 |
| 02 流水线与交付 | [`Sonar与Artifactory.md`](docs/02-流水线与交付/Sonar与Artifactory.md) | 质量门禁 `cicd-gate`、制品上传与校验、故障速查 |
| 02 流水线与交付 | [`JFrog制品库使用手册.md`](docs/02-流水线与交付/JFrog制品库使用手册.md) | 仓库布局、上传下载、build-info 与清理策略 |
| 02 流水线与交付 | [`OpenProject部署与集成.md`](docs/02-流水线与交付/OpenProject部署与集成.md) | PG + web/worker/cron 部署、四项集成与角色映射 |
| 02 流水线与交付 | [`镜像与制品拉取.md`](docs/02-流水线与交付/镜像与制品拉取.md) | Harbor / Artifactory / Nexus 三处归档与拉取命令 |
| 02 流水线与交付 | [`CI凭据治理.md`](docs/02-流水线与交付/CI凭据治理.md) | 凭据审计、最小权限动作、轮换 SOP |
| 02 流水线与交付 | [`流水线安全与构建监控.md`](docs/02-流水线与交付/流水线安全与构建监控.md) | 构建凭证隔离、构建时长/成功率指标接入 |
| 03 身份与账号 | [`统一身份SSO-Keycloak.md`](docs/03-身份与账号/统一身份SSO-Keycloak.md) | realm/LDAP 联邦/OIDC client，逐服务对接与回滚 |
| 03 身份与账号 | [`OpenLDAP目录.md`](docs/03-身份与账号/OpenLDAP目录.md) | 目录结构、组继承、权限矩阵、遗留条目清理 |
| 03 身份与账号 | [`LDAP新增用户手册.md`](docs/03-身份与账号/LDAP新增用户手册.md) | 建号 → 入组 → 同步 → 验证 → 离职 |
| 04 可观测与告警 | [`可观测性.md`](docs/04-可观测与告警/可观测性.md) | 组件与抓取矩阵、能力边界、黑盒探测 |
| 04 可观测与告警 | [`告警规则体系.md`](docs/04-可观测与告警/告警规则体系.md) | 12 组 69 条规则的判定逻辑、阈值依据与误报治理 |
| 04 可观测与告警 | [`告警接入.md`](docs/04-可观测与告警/告警接入.md) | 路由/分组/抑制、钉钉加签接入与 errcode 排障 |
| 04 可观测与告警 | [`Grafana看板体系.md`](docs/04-可观测与告警/Grafana看板体系.md) | 13 张看板职责、provisioning 机制、首页全局筛选 |
| 04 可观测与告警 | [`OpenTelemetry可观测性.md`](docs/04-可观测与告警/OpenTelemetry可观测性.md) | Collector 拓扑、OTLP 接入、资源属性规范 |
| 04 可观测与告警 | [`OpenTelemetry微服务实战.md`](docs/04-可观测与告警/OpenTelemetry微服务实战.md) | 三语言微服务的埋点、跨服务 trace 与 RED 指标 |
| 04 可观测与告警 | [`Prometheus改造Thanos长期存储.md`](docs/04-可观测与告警/Prometheus改造Thanos长期存储.md) | sidecar→MinIO→store→query→compactor 与回滚 |
| 04 可观测与告警 | [`企业微信告警接入教程.md`](docs/04-可观测与告警/企业微信告警接入教程.md) | 复用 wechat-bridge，把 critical 接进企业微信 |
| 04 可观测与告警 | [`AI告警研判.md`](docs/04-可观测与告警/AI告警研判.md) | Ollama + 宿主网关：告警旁路研判、日志归因、模型坑 |
| 05 组件与测试 | [`组件清单.md`](docs/05-组件与测试/组件清单.md) | 全部系统的职责与边界、一次提交走过的链路 |
| 05 组件与测试 | [`验收测试用例.md`](docs/05-组件与测试/验收测试用例.md) | 链路用例、实测时序、回归清单 |
| 05 组件与测试 | [`Nexus制品仓库.md`](docs/05-组件与测试/Nexus制品仓库.md) | 仓库创建、Maven settings、proxy/release 策略 |
| 05 组件与测试 | [`Rancher部署与汉化.md`](docs/05-组件与测试/Rancher部署与汉化.md) | Helm 安装、证书、汉化与 Fleet 接入 |
| 05 组件与测试 | [`Rancher使用手册.md`](docs/05-组件与测试/Rancher使用手册.md) | 集群导入、项目/角色、应用商店与日常操作 |
| 05 组件与测试 | [`Jaeger分布式追踪.md`](docs/05-组件与测试/Jaeger分布式追踪.md) | Badger 存储、OTLP 接收、UI 检索与采样 |
| 05 组件与测试 | [`节点磁盘扩容与容器存储迁移.md`](docs/05-组件与测试/节点磁盘扩容与容器存储迁移.md) | 加盘 → LVM → containerd 目录迁移的完整步骤 |
| 05 组件与测试 | [`Gerrit实操练习手册.md`](docs/05-组件与测试/Gerrit实操练习手册.md) | `sandbox/lab` 沙箱：push 评审 → +2 合入 → 冲突 rebase |
| 06 安全与发布 | [`凭据与泄露审计.md`](docs/06-安全与发布/凭据与泄露审计.md) | 扫描处置、暴露面、钩子、匿名化、轮换优先级 |
| 06 安全与发布 | [`ArgoCD四环境隔离与灰度落地.md`](docs/06-安全与发布/ArgoCD四环境隔离与灰度落地.md) | AppProject 隔离、ApplicationSet、Rollouts 三层审批 |
| 06 安全与发布 | [`发布冻结与基线操作手册.md`](docs/06-安全与发布/发布冻结与基线操作手册.md) | 冻结/解冻/打基线/回滚 4 条命令 + 例外通道 |
| 07 mysql | [`MySQL双节点高可用方案设计.md`](docs/07-mysql/MySQL双节点高可用方案设计.md) | MHA 型架构、选主与脑裂防护设计 |
| 07 mysql | [`K8s单机验证环境.md`](docs/07-mysql/K8s单机验证环境.md) | 单节点模拟双库、故障注入与观察点 |
| 07 mysql | [`ha-agent工程化改造.md`](docs/07-mysql/ha-agent工程化改造.md) | Go 版 ha-agent、P0 五条判定、一致性防护 |
| 08 服务网格 | [`Istio服务网格.md`](docs/08-服务网格/Istio服务网格.md) | 安装、注入、mTLS、路由/灰度/故障注入验证 |
| 08 服务网格 | [`Istio服务网格手册.md`](docs/08-服务网格/Istio服务网格手册.md) | 日常操作：VirtualService/DestinationRule/Gateway 模板 |

### 7.3 manifests 目录（104 个文件）

| 目录 | 文件数 | 内容 |
| --- | --- | --- |
| `argocd/` | 6 | install、app、project、rbac、notifications、repo 凭据 |
| `argocd-zh/` | 3 | 中文代理（nginx 注词库） |
| `monitoring/` | 24 + 13 json | Prometheus/Alertmanager/规则/blackbox/Grafana/看板/Loki/Tempo/OTel/Thanos |
| `jenkins/` | 12 | JCasC、RBAC、agent、共享库、SMTP、webhook |
| `istio/` | 9 | istiod、ingressgateway、PeerAuth、VirtualService、DestinationRule |
| `podinfo/` | 9 | 遗留示例应用的基线清单（工作负载已下线） |
| `gateway/` | 4 | namespace+endpoints、nginx conf、deployment/service、CoreDNS 区 |
| `openproject/` | 3 | base、PG、cache/cron |
| `tracing/` | 3 | Jaeger、storage、service |
| `demo-app/` | 4 | 演示应用 |
| `keycloak/` `nexus/` `rollouts/` `sonar/` `artifactory/` `webapp/` | 各 2 | 组件基础清单 |
| `harbor/` `infra/` | 各 1 | Harbor values、基础设施杂项 |
| 根目录 | 4 | `argocd-install.yaml`、`calico.yaml`、`gitlab.rb`、`kubeadm-config.yaml` |

### 7.4 scripts 分组（471 个脚本 / 28 组）

| 分组 | 数量 | 用途 |
| --- | --- | --- |
| `monitoring/` | 60 | Prometheus/规则/看板/Loki/Tempo/OTel 部署与校验 |
| `jenkins/` | 58 | Jenkins 部署、JCasC、共享库、流水线调试 |
| `mysql-ha/` | 42 | MySQL 高可用演练、ha-agent 构建与验收 |
| `pipeline/` | 23 | 端到端发版与并发场景验证 |
| `sonar-jfrog/` | 24 | Sonar / Artifactory 接入与账号审计 |
| `argocd/` | 18 | 安装、app 定义、同步与回滚 |
| `gateway/` | 114 | 域名路由、证书、后端 IP 校验（`432-check-backend-ips.sh`） |
| `ldap/` | 14 | 建号、建组、dump、同步 |
| `harbor/` `runner/` `k8s/` | 11 / 11 / 11 | 仓库配置、Runner 注册、集群初始化 |
| `gitlab/` `keycloak/` `openproject/` | 10 / 10 / 9 | 平台侧配置与集成 |
| `gitops/` `istio/` | 6 / 6 | GitOps 引导、网格治理 |
| `ci/` `secrets/` `tools/` | 5 / 6 / 5 | 凭据审计、渲染与扫描、`ssh_exec.py` |
| `app/` `nexus/` `tracing/` `aiops/` `verify/` `rancher/` `otel-demo/` `jfrog/` `probe/` | 4/4/3/3/7/2/2/1/1 | 各组件专项 |

根目录只有 `scripts/README.md`（分组索引、执行方式、凭据占位约定）。

### 7.5 其他代码目录

- `apps/otel-demo/`：**34 个文件**。`api-gateway`（Go）、`order-service`（Java + `opentelemetry-javaagent.jar`）、`payment-service`（Python）、`loadgen/load.py`、`k8s/`（namespace/redis/payment/order/api-gateway 五段清单）。
- `jenkins-pipeline/`：**1360 个文件**。`demo-maven/`（Maven 工程 + `Jenkinsfile` + `helm/maven-demo` chart）、`hello-nexus/`、`shared-library/`（`platform-lib` 全局库）。
- `repo-overlay/`：`.gitlab-ci.yml`（4 stage 定义）、`sonar-project.properties`。
- `deploy/`：`ci/publish-artifact.sh`、`base/{kustomization,rollout,services}.yaml`、`overlays/{dev,test,staging,prod}/`（`prod/analysis.yaml` 灰度分析、`dev/patch.json6902.yaml` 定点改镜像）。

---

## 8. 日常运维

### 8.1 发版（Jenkins 主链路）

```bash
# 触发：在本地 clone 的 demo-maven 仓库里 push 到 dev / test 分支，或推 tag
git commit -am "feat: xxx" && git push origin dev
# dev/test 直发对应环境；main 与 tag 需在 Jenkins 审批页点「批准」后发 prod-app
```

### 8.2 回滚

| 场景 | 操作 |
| --- | --- |
| Helm 部署回滚 | `helm -n prod-app history maven-demo` → `helm -n prod-app rollback maven-demo <REV>` |
| ArgoCD 回滚 | UI 选 `maven-helm-dev` → History → Rollback，或 `argocd app rollback maven-helm-dev <ID>` |
| 镜像回退 | 把 values 的 `image.tag` 改回上一个 `1.0.<n>-<sha12>`，`git push` 让 CI 重跑 |

### 8.3 常用回归 / 排障命令

```powershell
# 环境总览
python scripts\tools\ssh_exec.py "kubectl get nodes; kubectl get pods -A --no-headers | wc -l; kubectl -n argocd get applications.argoproj.io"

# 入口探测（域名状态码 + 证书链 + 301/421）
python scripts\tools\ssh_exec.py --script scripts\gateway\422-verify-routes.sh --timeout 180

# 监控栈自检（target / 规则）
python scripts\tools\ssh_exec.py "curl -s 10.98.134.245:9090/api/v1/targets | head -c 200; echo; curl -s 10.98.134.245:9090/api/v1/rules?type=alert | head -c 200"

# 业务可用性 + 真实 trace
python scripts\tools\ssh_exec.py "curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:30081/healthz"

# LDAP 现状（12 条目 / 5 组）
python scripts\tools\ssh_exec.py --script scripts\sonar-jfrog\1120-ldap-dump.sh --timeout 90

# CI 凭据审计（GitLab 变量 vs K8s Secret vs Jenkins 凭据）
python scripts\tools\ssh_exec.py --script scripts\ci\600-audit-credentials.sh --timeout 200
```

### 8.4 故障影响面（谁挂了会怎样）

| 服务 | 挂了的影响 |
| --- | --- |
| OpenLDAP | **全站登录失效**（Keycloak、Artifactory 都回源它），已登录会话短期可用 |
| Keycloak | 各系统统一登录不可用；本地应急账号仍可进 |
| GitLab | 无法提交 / 触发流水线；ArgoCD 按现有状态继续运行 |
| Runner | GitLab CI 排队不动，Jenkins 链路不受影响 |
| Harbor | 推拉镜像失败；已在本地的镜像仍可跑（`imagePullPolicy: Always` 除外） |
| Sonar | 质量门禁失败 → **流水线阻断**（设计上的「宁可不上线」） |
| Artifactory | 卡在制品阶段，旧版本继续跑 |
| ArgoCD | `maven-helm-*` 不自动同步，Helm 链路仍可发 |
| Jenkins | 主构建出口中断，ArgoCD 链路可兜底 |
| Prometheus | 看板与告警全瞎；Grafana 数据源报错 |
| Alertmanager | 规则仍在评估，但告警发不出去 |
| 网关（gateway） | 18 个域名全断，NodePort 仍可应急 |
| Istio istiod | 已有 sidecar 保持最后配置，新 Pod 注入失败 |

一句话：**LDAP/Keycloak 是「人」的单点，Harbor 是「镜像」的单点，GitLab 是「变更」的单点，gateway 是「入口」的单点**。

---

## 9. 容量与资源

### 9.1 磁盘

| 挂载点 | 容量 | 已用 | 用途 |
| --- | --- | --- | --- |
| `/`（`rlm-root`） | 64G | 44G（69%） | 系统、GitLab、`/data` |
| `/var/lib/containerd`（独立盘 `sdb`） | 100G | 43G（43%） | 镜像与容器层 |
| `/home`（`rlm-home`） | 31G | 637M（3%） | 用户目录 |

`/data` 合计 20G，前几位：`harbor` 15G、`jenkins` 985M、`mysql-ha` 805M、`backups` 793M、`thanos` 471M、`artifactory` 466M、`sonarqube` 406M、`monitoring` 268M。

> 容器存储已从根盘迁到独立 100G 数据盘（`/var/lib/containerd`），根盘压力从 82% 降到 69%。扩容与迁移过程见 [`节点磁盘扩容与容器存储迁移.md`](docs/05-组件与测试/节点磁盘扩容与容器存储迁移.md)。

### 9.2 内存与 CPU

- 宿主 31 GiB，已用约 25 GiB（含 6.7 GiB buff/cache），可用 6.4 GiB。
- 内存 Top：`artifactory` 2.5 GiB、`sonarqube` 2.3 GiB、`kube-apiserver` 2.0 GiB、`openproject-web` 1.3 GiB、`rancher` 1.1 GiB、`nexus` 1.0 GiB、`jenkins` 986 MiB、`prometheus` 872 MiB。
- CPU 请求 7.81 核（48%），限制 48.3 核（301%，超卖）；内存请求 14.3 GiB（45%），限制 47.1 GiB（150%）。
- Pod 密度 104 / 110（96%），`PodDensityHigh` 已触发——再加组件前先调大 `kubelet --max-pods` 或拆节点。

### 9.3 存储

17 个 PVC 分两类：

- **手工 static PV（16 个）**：`local-*` / `*-pv` 命名，绑 `/data` 下的 hostPath，SC 为空。Harbor（registry 30Gi）、Sonar、Artifactory、Jenkins、Keycloak、OpenProject、Nexus、Loki 都在这套上。迁移节点需同步 `/data`。
- **Longhorn 动态卷（1 个）**：`tracing/jaeger-badger` 5Gi，SC `longhorn`（默认 SC，replica 3）。单节点下 3 副本无处分片，卷状态 `degraded`——单节点环境应把 `default-replica-count` 调为 1。

---

## 10. 版本矩阵

| 组件 | 版本 |
| --- | --- |
| 操作系统 / 硬件 | Rocky Linux 10.2（Red Quartz），16 核 / 31 GiB / 内核 6.12，单机 |
| Kubernetes | v1.32.13（kubeadm 单节点；containerd v2.4.2、Calico v3.32.3、CoreDNS v1.11.3、metrics-server v0.7.2） |
| GitLab CE | 19.6.1（Omnibus RPM，宿主 `:80`） |
| GitLab Runner | 19.6.1（shell executor + podman，`concurrency=1`） |
| Harbor | v2.15.4（Helm，NodePort 30090，Trivy 已开） |
| ArgoCD | v3.6.6（Dex v2.46.0、Redis 8.10.1、中文代理 30082） |
| Argo Rollouts | v1.8.1 |
| Keycloak | 26.6（realm `corp`，LDAP 联邦 READ_ONLY） |
| OpenLDAP / phpLDAPadmin | osixia/openldap 1.5.0 / 0.9.0（podman） |
| Jenkins | 2.592（jdk25 周版，K8s Cloud Pod agent） |
| SonarQube | 10.7-community + sonar-auth-oidc-plugin 2.1.1 |
| JFrog Artifactory | OSS 7.104.7 |
| Sonatype Nexus | 3（`library/nexus3`） |
| OpenProject | 15-slim（web/worker/cron + PG 16 + memcached） |
| PostgreSQL | 16（Keycloak / Sonar / Artifactory / OpenProject / Harbor 各自独立实例） |
| Istio | 1.31.5（istiod + proxyv2） |
| ingress-nginx | v1.15.1（VIP `192.168.200.201`，metrics 10254 已开） |
| cert-manager | v1.21.3 |
| MetalLB | v0.14.9（池 `192.168.200.200-215`，L2） |
| Longhorn | v1.12.2（默认 SC） |
| Rancher | v2.13.3（Fleet v0.14.3、Turtles v0.25.4、CAPI v1.10.6） |
| 监控栈 | Prometheus v2.55.1、Alertmanager v0.27.0、kube-state-metrics 2.14.0、node-exporter v1.8.1、blackbox-exporter v0.25.0、Grafana **11.3.0** |
| 日志 / 链路 | Loki 3.2.1、Tempo 2.6.1、Jaeger（`tracing` ns）、OTel Collector contrib 0.160.0 |
| 长期存储 | Thanos v0.36.1（query/store/compactor）+ MinIO |
| 网关 | nginx 1.27-alpine（ConfigMap 驱动，2 副本） |
| 业务应用 | maven-demo `1.0.66-1125220f4d83`（prod-app / maven-gitops-dev / maven-gitops-test），dev-app 保留 `1.0.64` 与 `1.0.65` 做 Istio 灰度对比；otel-demo 三语言 `1.0.0` |
| AI 研判 | Ollama 0.33.2（Windows 宿主）+ `qwen2.5:7b-instruct` / `deepseek-r1:8b` / `bge-m3`；aiops-gateway（宿主 systemd `:8095`，**当前未运行**） |

---

## 11. 已知缺口

按影响面排序，全部为 2026-12-10 实测确认的现存问题。

1. **告警最后一跳断了（最高优先级）**：Alertmanager 默认 `receiver: aiops` 指向 `http://192.168.200.12:8095/alert`，而 `:8095` 当前**无监听**，`curl` 返回 `000`。后果是 69 条规则算得出来、`AlertmanagerNotifyFailing` 也一直 firing，但没有任何一条告警真正送达人。三条修复路径：拉起宿主 `aiops-gateway` 服务 / 把默认 receiver 切 `wechat-ops` / 切 `email-ops`（需先填 SMTP）。
2. **两个入口域名是死的**：`podinfo.corp.local` 与 `webapp.corp.local` 返回 502，因为 `ns podinfo` / `ns webapp` 已无任何工作负载，而网关配置与证书 SAN 仍保留这两条。要么恢复负载，要么从 gateway CM 与证书里删掉，避免探测长期误报（`EntryProbeFailed` 正在 firing）。
3. **仓库与集群配置漂移**：`manifests/gateway/20-nginx-config.yaml` 只有 14 个 server 段，集群 CM 已有 18 段（多 `openproject` / `nexus` / `rancher` / `jaeger`）。直接 `kubectl apply` 仓库文件会把 4 个域名的路由删掉。
4. **单节点全栈，无高可用**：控制面、GitLab、Harbor、Keycloak、Prometheus 全单实例；节点重启即全站中断。Pod 密度已 96%，再加组件会撞 `max-pods=110`。
5. **存储双轨且 Longhorn 未收敛**：16 个 PVC 仍绑 `local-*` hostPath PV（迁移节点要同步 `/data`），只有 Jaeger 用了 Longhorn；且单节点下 Longhorn 默认 3 副本导致卷 `degraded`，应把 `default-replica-count` 改为 1。
6. **备份只有目录，没有调度证据**：`/data/backups` 793M，但未见 CronJob / systemd timer 在做定期备份，更没做过恢复演练。这是单节点环境下最该补的一项。
7. **GitLab CI 链路运行态下线**：`root/podinfo` 的 `deploy` 分支、Runner、`repo-overlay/.gitlab-ci.yml` 都在，但容器侧无负载、ArgoCD 无对应 Application。当前实际发版走 Jenkins + Helm。
8. **LDAP 目录有越权遗留**：Base 下直接建了 `cn=test` 组（不在 `ou=groups`），`cn=gao fei` 的 DN 含空格，另有一个中文名条目编码异常。经 Keycloak 会带出非预期组。清理步骤见 [`OpenLDAP目录.md`](docs/03-身份与账号/OpenLDAP目录.md) 2.3。
9. **Artifactory OSS 限制**：无 OIDC、无 REST 建仓、无法按仓库授权（`/api/security/*` 返回 Pro-only），只能继续用 `admin` + LDAP 直连。
10. **TLS 只到入口层**：客户端到 VIP 是 https，集群内部仍是明文（Pod 间 http、LDAP 389）。另外 Alertmanager 的 SMTP 仍是 `smtp.example.com` 占位，即使把默认 receiver 切到 `email-ops` 也发不出去。
11. **监控自身无 HA 且保留期短**：Prometheus 单副本、`retention.time=1w`（186687 条序列），历史靠 Thanos 转存 MinIO；Prometheus 挂掉期间指标不落盘。
12. **Grafana 仍是本地 admin 登录**：未见 OIDC 配置，与其余 5 个系统的 Keycloak 统一登录不一致；`sonar.forceAuthentication=true` 导致匿名 API 一律 401，自动化脚本需带 token。

---

## 12. 使用约束与坑位

1. **服务器不能直连 Docker Hub / GitHub**：镜像走 `docker.m.daocloud.io`（docker.io）、`m.daocloud.io`（registry.k8s.io）；GitHub 代码走 `gh-proxy.com` 前缀代理。
2. **containerd 2.x 仓库配置**必须写在 `[plugins.'io.containerd.cri.v1.images'.registry] config_path = '/etc/containerd/certs.d'`，旧写法不生效。
3. **Harbor `library` 项目私有**：每个需要拉镜像的命名空间都要一份 `harbor-regcred`。
4. **网关用 ClusterIP 静态写死后端，不用 DNS**：宿主侧代理会把 `*.corp.local` 解析成 `198.18.0.x` 伪地址，`resolver` 写法会导致 502。Service 重建后 IP 变化，跑 `scripts/gateway/432-check-backend-ips.sh` 对比并更新 CM。
5. **Windows 下避免 `$()`**：PowerShell 会先行展开，复杂命令写成 `.sh` 用 `--script` 执行。
6. **远端命令避免嵌套引号**：多行脚本一律写本地文件 + `--put` + `bash /root/x.sh`；Python 多行用 `python3 - <<'PY'` heredoc。
7. **改网关路由、Grafana 口令、Alertmanager 配置必须重启**：CM/Secret 是启动时注入，不重启不生效。
8. **Grafana 看板的 ConfigMap 超过 etcd 对象上限**：`grafana-dashboards` 有 741444 字节，普通 `kubectl apply` 报 `Too long: may not be more than 262144 bytes`，必须 `kubectl apply --server-side --force-conflicts`。
9. **Loki 流选择器不允许空匹配**：Grafana 变量 `allValue` 要写 `.+`（不能是 `.*`），否则报 `queries require at least one regexp or equality matcher`。标签用 OTel 命名：`k8s_namespace_name` / `k8s_pod_name` / `k8s_container_name`，**不是** `namespace`。
10. **节点变量必须 join `node_uname_info`**：`node_uname_info` 的 `instance` 是 `node-exporter.monitoring.svc.cluster.local:9100` 而不是 IP，直接按 `$node` 过滤选节点不生效，得写 `* on(instance) group_left(nodename) node_uname_info{nodename=~"$node"}`。
11. **集群变量不要用 `label_values(up, cluster)`**：会多出假值（如 `ISPN`），用 `label_values(kube_node_info, cluster)`。
12. **LDAP 组成员变更后要重新登录**：各系统靠登录时的 `memberOf` / `groups` 刷新；GitLab CE 无 LDAP 组同步，组权限由 `ldap-gitlab-sync.timer` + API 赋权。
13. **istio sidecar 证书剩余时间偏短是正常的**：sidecar TTL 24h、过半即轮换，实测剩余 0.6~1 天。告警阈值必须用秒级（`< 3600`），不能用「小于 3 天」。
14. **CPU 节流率单看比率会误报**：节点上几十毫核的容器也能算出 80%+ 节流率，判定要叠加「用量 > 0.2 核」守卫。
15. **`deepseek-r1:8b` 的 thinking 会吃掉 token 预算**：`num_predict<=1000` 时常全用于思考、`content` 为空，且 `think:false` 无效；AI 研判默认用 `qwen2.5:7b-instruct`。

> 文档维护约定：新增/停用任何组件，先改本文件「现状快照 / 部署形态 / 入口表 / 版本矩阵」，再同步对应 `docs/` 正文，最后跑一次 `python scripts\secrets\scan.py` 与断链检查。详细索引与阅读顺序见 [`docs/README.md`](docs/README.md)。