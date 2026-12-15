# 单节点云原生 CI/CD 与可观测平台

一台 Rocky Linux 单机上的完整云原生平台：kubeadm 拉起 Kubernetes v1.32，其上叠 **CI/CD（GitLab + Jenkins + Harbor + SonarQube + Artifactory + Nexus + ArgoCD + Argo Rollouts）、身份基座（OpenLDAP + Keycloak）、可观测（指标 Prometheus + Thanos + Grafana、日志 ELK、链路 OTel Collector + Jaeger）、服务网格（Istio）、入口与证书（MetalLB + Gateway API/Istio + ingress-nginx + cert-manager）、存储（Longhorn）、集群管理（Rancher）**，以及一套三语言微服务用于端到端验证。

本文件是**现状总览**，数字均为现场实测（`kubectl` / `curl` / API 查询），不是设计目标。第 1 节与第 9 节为 2026-12-14 复测，其余章节为 2026-12-10 基线。目录与文档索引覆盖仓库全量内容。逐篇操作手册见 [`docs/README.md`](docs/README.md)。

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
| 命名空间 | 46 个 |
| Pod | **114 个**（111 Running + 3 Completed）；`maxPods` 已调到 250 → 密度 46% |
| Service | **89 个 ClusterIP + 3 个 LoadBalancer，0 个 NodePort**（2026-12-12 全部收敛） |
| CPU 请求 / 限制 | 11.46 核（71%） / 68.1 核（425%，严重超卖） |
| 内存请求 / 限制 | 20.1 GiB（56%） / 62.0 GiB（173%） |
| 入口域名 | **19 个** `*.corp.local` 全部经 `Gateway/corp`（K8s Gateway API + Istio，VIP `192.168.200.210`），按 `551-verify-gateway-api.sh` 逐条回归 |
| 镜像仓库 | Harbor `library` 34 个仓库、`trivy` 2 个；另有 Artifactory / Nexus 存制品与依赖 |
| Git 仓库 | GitLab 4 个项目 / 16 个账号 |
| 账号目录 | OpenLDAP 12 个人员条目（10 个 `uid=` + 2 个 `cn=`）、5 个组 |
| 监控 | **41 个抓取目标全部 up**；**66 条告警规则 / 12 组**；**12 张 Grafana 看板**；firing **0 条**（`Watchdog` 心跳已于 2026-12-14 删除） |
| 日志 | **ELK 8.15.3**（ES + Kibana + Logstash + Filebeat）集群 green：**25 个索引 / 229 万条文档 / 41 主分片**；Loki 已缩容到 0 |
| 链路 | **Jaeger v2.23.0** 收到真实 trace（OTel Collector → OTLP gRPC，实测能查到 api-gateway → `order-service` 的 `POST /orders` 子 span）；Tempo 已缩容到 0 |
| 存储 | 18 个 PVC：17 个手工 static PV + 1 个 Longhorn 动态卷 |

### 1.2 已落地的能力（不是规划）

- **两套 CI 并行**：GitLab CI（4 stage 定义与 Runner 保留，回写 `deploy` 分支的主链路运行态已下线）与 Jenkins 8 阶段（Maven 打包 → Kaniko 构建 → 制品 → Helm 部署），后者是当前主力。
- **多环境部署实证**：`prod-app`（2 副本，`1.0.66`）、`test-app`（`1.0.66`）、`maven-gitops-dev` / `maven-gitops-test`（`1.0.66`）、`dev-app`（`1.0.64` + `maven-demo-v2` `1.0.65` 做 Istio 灰度对）。
- **GitOps 双应用**：ArgoCD `maven-helm-dev` / `maven-helm-test` 指向 `helm/maven-demo`，状态 `Synced + Healthy`。
- **三条链各一个后端（2026-12-13 收敛）**：指标 = Prometheus 抓取 + Thanos 长期存储，Grafana 是唯一看板出口；日志 = ELK（Filebeat → Logstash → ES → Kibana）；链路 = OTel Collector → Jaeger v2。**Loki / Tempo 已缩容到 0 副本**，清单与 ConfigMap 留着但不参与。看板 12 张、告警 67 条规则 + 4 个 receiver。
- **服务网格**：Istio 1.31.5（istiod + ingressgateway），`dev-app` / `otel-demo` / `staging-app` 三个命名空间已开启 sidecar 注入，mTLS 与流量治理已验证。
- **统一入口**：内部 CA 签发的通配符证书（`*.corp.local`，2029-03 到期），MetalLB L2 只保留 **1 个在役 VIP**（`.210`；`.200` / `.201` 已于 2026-12-15 收敛）。

---

## 2. 快速开始

### 2.1 客户端准备（一次性）

1. **hosts**：19 个域名指向 VIP `192.168.200.210`（Windows：`C:\Windows\System32\drivers\etc\hosts`）。
2. **信任内部 CA**：导入仓库根目录的 `corp-ca.crt`（`CORP Internal CA`）。
3. 浏览器访问 `https://gitlab.corp.local`，点「Keycloak 统一登录」。

完整步骤（Windows 证书导入、Host 头校验、404 排障）见 [`docs/20-入口与安全/gateway/08-设计/访问层与证书.md`](docs/20-入口与安全/gateway/08-设计/访问层与证书.md) 第 7 节；入口迁移期的 7 个坑见 [`GatewayAPI-迁移排障.md`](docs/20-入口与安全/gateway/06-排障/GatewayAPI-迁移排障.md)。

### 2.2 本机跑命令

```powershell
# 依赖：Python 3 + paramiko；凭据全部从 .env 读（无默认口令）
cp .env.example .env        # 填真实值；.env 已被 .gitignore 忽略

python scripts\tools\ssh_exec.py --ping                        # 连通性
python scripts\tools\ssh_exec.py "kubectl get nodes; kubectl get pods -A | tail -5"
python scripts\tools\ssh_exec.py --script scripts\gateway\551-verify-gateway-api.sh --timeout 180
```

- `--script` 执行的脚本里若有 `__VAR__` 占位，`ssh_exec.py` 会**先按 `.env` 渲染再上传**，不需要手工替换。
- 其它脚本单独渲染：`python scripts\secrets\render.py <脚本> --out rendered\x.sh`。

### 2.3 三条最常用的健康检查

```powershell
# ① 入口：19 个域名逐条比对基线 + 老 NodePort 端口是否真的关了 + Service 类型统计
python scripts\tools\ssh_exec.py --script scripts\gateway\551-verify-gateway-api.sh --timeout 240
#    看到什么算成功：19 站每行结尾都没有 ★；Gateway 三态全 True；
#                  最后「已无 NodePort 类型服务」且仓库与线上 diff 为空

# ② 监控：target 数 / 告警条数 / 看板数（Prometheus 只有 ClusterIP，所以在服务器上直连）
python scripts\tools\ssh_exec.py --script scripts\monitoring\730-quick-stat.sh --timeout 120
#    看到什么算成功：targets_total=41 up=41 down=0 → 「结论：全部 target 在线」

# ③ 全链路：往 otel-demo 下一单，拿到 trace_id 并回查 Jaeger
python scripts\tools\ssh_exec.py --script scripts\otel-demo\10-checkout-smoke.sh --timeout 120
#    看到什么算成功：JSON 里有 "status":"PAID" 和 "trace_id":"..."，最后打印 Jaeger 链接
```

三条都要连服务器，所以统一走 `ssh_exec.py`。**不要再直接 curl `127.0.0.1:30081` 之类的端口**——NodePort 已经全部关闭（见 [4.2](#42-nodeport-已全部关闭2026-12-12-收敛)）。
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
   GitLab :80      Jenkins :80     Harbor :80      SonarQube :9000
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
│  ELK（日志） Jaeger（链路）     │   │  .200 istio-ingress     │
│ OTel Collector（DaemonSet）     │   │  .201 ingress-nginx     │
│ Grafana（12 看板，5 全局变量）   │   │  .210 GW API（主入口）   │
│ Alertmanager → aiops/钉钉/微信  │   │ cert-manager + 内部 CA   │
└────────────────────────────────┘   └────────────────────────┘
```

一句话概括：

- **OpenLDAP 是唯一账号源**，Keycloak 只做「联邦 + 发牌」，业务系统不各自建号；
- **GitLab 是源码与流水线定义的中心**，**Jenkins 是当前真实在跑的构建执行者**；
- **Harbor 存镜像、Artifactory 存交付制品、Nexus 存 Maven 依赖**，三者职责不重叠；
- **Sonar 是上线前的闸门**，ArgoCD 与 Helm 是两种上线方式，都只认 Git；
- **三条链互不重复**：指标只有 Prometheus + Thanos（Grafana 唯一出口），日志只有 ELK 一条链，链路只有 OTel Collector → Jaeger。

### 3.2 部署形态（谁在 K8s，谁在宿主机）

| 组件 | 部署方式 | 入口 | 副本 |
| --- | --- | --- | --- |
| Kubernetes v1.32.13 | kubeadm 单节点，containerd 2.4.2，Calico 3.32.3 | `:6443` | 1 node |
| GitLab CE 19.6.1 | 宿主机 RPM（omnibus，自带 nginx/PG/Redis/Gitaly） | `:80` | — |
| GitLab Runner 19.6.1 | 宿主机 systemd（shell executor + podman，`concurrency=1`） | — | 1 |
| OpenLDAP 1.5.0 | podman 容器 + systemd | `:389` | 1 |
| phpLDAPadmin 0.9.0 | podman 容器 + systemd | `:8090` | 1 |
| Harbor v2.15.4 | K8s `ns harbor`（Helm） | `harbor.corp.local`（后端 `harbor:80`） | core/jobservice/nginx/portal/registry/trivy/db/redis = 8 |
| ArgoCD v3.6.6 | K8s `ns argocd` | `argocd.corp.local`（中文版走 `argocd-zh-proxy`） | 7 Deployment + redis |
| Argo Rollouts v1.8.1 | K8s `ns argo-rollouts` | — | 1 |
| Keycloak 26.6 | K8s `ns keycloak` | `keycloak.corp.local`（后端 `keycloak:80`） | keycloak + db = 2 |
| Jenkins 2.592（jdk25 周版） | K8s `ns jenkins`（JCasC） | `jenkins.corp.local`（后端 `jenkins:80`） | 1 |
| SonarQube 10.7-community | K8s `ns sonar` | `sonar.corp.local`（后端 `sonarqube:9000`） | sonarqube + db = 2 |
| JFrog Artifactory OSS 7.104.7 | K8s `ns artifactory` | `artifactory.corp.local`（后端 `artifactory-router:8082`） | artifactory + db = 2 |
| Sonatype Nexus 3 | K8s `ns nexus` | 经网关 `nexus.corp.local` | 1 |
| OpenProject 15 | K8s `ns openproject` | 经网关 `openproject.corp.local` | web/worker/cron/cache/db = 5 |
| podinfo / webapp | **已下线**（网关 server 段、证书 SAN、探测目标均已移除，2026-12-12） | — | 0 |
| maven-demo | K8s `ns dev-app` / `test-app` / `prod-app` | `maven-demo-{dev,prod}.corp.local`（VIP `192.168.200.210`，http 与 https 均可） | 1 / 1 / 2 |
| otel-demo | K8s `ns otel-demo` | 仅集群内 ClusterIP `api-gateway:8080`（无对外域名） | api-gateway/order/payment/redis = 4 |
| MetalLB v0.14.9 | K8s `ns metallb-system` | VIP 池 `192.168.200.200-215` | controller + speaker = 2 |
| **Gateway API v1.2.1 + Istio 1.31.5** | K8s `ns gateway`（`Gateway/corp`，Istio 自动派生 `corp-istio`） | VIP `192.168.200.210:80/443` | corp-istio 1 + auth-proxy 2 |
| ~~ingress-nginx v1.15.1~~ | **已卸载**（2026-12-15）；longhorn 改走 `.210` 的 HTTPRoute + Basic Auth | — | 0 |
| cert-manager v1.21.3 | K8s `ns cert-manager` | — | 3 |
| Istio 1.31.5 | K8s `ns istio-system` | 控制面只留 istiod（ingressgateway 已回收） | istiod + egressgateway = 2 |
| Kiali v2.36.0（Istio UI） | K8s `ns istio-system` | 网关 `https://kiali.corp.local`（Basic Auth） | 1 |
| Longhorn v1.12.2 | K8s `ns longhorn-system` | `longhorn.corp.local`（经 gateway） | 19 个 Pod |
| Rancher v2.13.3 | K8s `ns cattle-*`（含 Fleet / Turtles / CAPI） | `rancher.corp.local`（后端 `rancher:443`） | 8 个 Pod |
| Prometheus / Alertmanager / Grafana | K8s `ns monitoring` | 经网关（Basic Auth） | 15 个 Pod |
| Thanos（query/store/compactor + MinIO） | K8s `ns monitoring` | `thanos.corp.local`（后端 `thanos-query:10902`） | 4 |
| Loki / Tempo | Deployment 仍在 `ns monitoring`，但**副本已置 0、Service 已删**（2026-12-13 收敛） | — | 0 |
| Elasticsearch / Kibana / Logstash / Filebeat 8.15.3 | K8s `ns elk` | Kibana `kibana.corp.local`；ES 仅集群内 `elasticsearch:9200` | 4 个 Pod |
| Jaeger | K8s `ns tracing` | `jaeger.corp.local`（后端 `jaeger:16686`） | 1 |
| OTel Collector 0.160.0 | K8s `ns monitoring`（DaemonSet） | `otel-collector:4317/4318`（**只做链路**，出口 Jaeger） | 1 |
| metrics-server v0.7.2 | K8s `ns kube-system` | ClusterIP | 1 |
| HPA（autoscaling/v2） | `hpa-demo/cpu-burner`（演示 1~5）、`test-app/maven-demo`（1~3，CPU 70%） | — | 见 [`docs/10-平台基础/kubernetes/07-配置/HPA自动扩缩容.md`](docs/10-平台基础/kubernetes/07-配置/HPA自动扩缩容.md) |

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

`push main` → `quality-gate` → `build-image`（podman → Harbor）→ `artifact-publish`（Artifactory）→ `update-manifest`（回写 `deploy` 分支）→ ArgoCD 同步。`root/podinfo` 的 `deploy` 分支仍在，Runner 仍注册为 `podinfo-shell-podman`；但 `ns podinfo` / `ns webapp` 已无工作负载，ArgoCD 也没有对应 Application，**这条链路当前不产生部署**。恢复方法见 [`docs/30-交付流水线/jenkins/08-设计/CI-CD流水线.md`](docs/30-交付流水线/jenkins/08-设计/CI-CD流水线.md)。

**B. GitOps 链路（ArgoCD，2 个应用在管）**

| Application | 源 | 目标命名空间 | 状态 |
| --- | --- | --- | --- |
| `maven-helm-dev` | `demo-maven` → `helm/maven-demo` | `maven-gitops-dev` | Synced / Healthy |
| `maven-helm-test` | `demo-maven` → `helm/maven-demo` | `maven-gitops-test` | Synced / Healthy |

`pipeline/gitlab-overlay/` 另有 `.gitlab-ci.yml` 与 kustomize overlay（`manifests/kustomize/overlays/{dev,test,staging,prod}`，`prod` 带 `analysis.yaml`），是 Podinfo 链路的遗留资产与灰度参考。

**C. 登录链路**

```
浏览器 → 各系统「统一登录 / Keycloak」按钮
       → keycloak.corp.local/realms/corp（密码校验回源 LDAP，READ_ONLY）
       → 回调各系统 → token 带 groups → 各系统按组授权
```

Artifactory 例外：UI 直接 LDAP bind（OSS 版无 OIDC）。

**D. 观测链路（2026-12-13 收敛后：三条链各一个后端，互不重复）**

```
业务 Pod（otel-demo / maven-demo / Istio sidecar）
   │
   ├─ stdout ─► Filebeat（DaemonSet）─► Logstash ─► Elasticsearch ─► Kibana
   │                                                25 索引 / 229 万条 / green
   │
   ├─ /metrics ─► Prometheus（41 target + 67 条规则）─► Thanos（MinIO）─► Grafana
   │
   └─ OTLP ─► OTel Collector（DaemonSet，只做链路）
                 ├─► Jaeger v2（otlp/jaeger，唯一 trace 后端）
                 ├─ spanmetrics ─► Prometheus（服务级 RED：calls_total + duration 直方图）
                 └─ servicegraph ─► Prometheus（服务调用关系，接替原 Tempo 的 metrics-generator）
```

Grafana 里只剩两个数据源：`Thanos`（指标）和 `Elasticsearch`（日志）。**链路不进 Grafana**，看 trace 去 `https://jaeger.corp.local`。

实测（2026-12-14）：`scripts/otel-demo/10-checkout-smoke.sh` 下单返回 `"status":"PAID"`、`elapsed_ms=9`、`trace_id=7066e429…`；脚本轮询第 3 次（约 9 秒）在 Jaeger `/api/traces/<id>` 命中——root span 是 api-gateway 的 `POST /api/checkout`，子 span 是 order-service 的 `POST /orders`，`CHILD_OF` 引用完整。**注意 collector 的 batch 默认 10 秒才落库，下单后立刻查必然 404**，脚本已内置 30 秒轮询。

---

## 4. 入口与端口

### 4.1 统一 HTTPS 入口（日常走这里）

入口 = MetalLB VIP `192.168.200.210` + **`Gateway/corp`（K8s 官方 Gateway API v1.2.1，Istio 1.31.5 实现）** + 内部 CA 通配符证书（`CN=gateway.corp.local`，SAN 含 `*.corp.local`，2029-03 到期）。路由由 19 条 `HTTPRoute` 声明，`backendRef` 写 Service 名，由控制面解析 Endpoints（不再硬编码 ClusterIP）。6 个无认证能力的站点经独立 `auth-proxy`（nginx）叠 Basic Auth。

> 2026-12-15 迁移完成：`.210` 的响应头已是 `server: istio-envoy`，旧 nginx 方案缩容到 0（Service 挪到 `.213`）仅留回滚。清单在 [`manifests/gateway-api/`](manifests/gateway-api/)，设计与踩坑见 [`GatewayAPI-迁移设计与决策.md`](docs/20-入口与安全/gateway/08-设计/GatewayAPI-迁移设计与决策.md)。

**19 个域名全部在这一个入口上**，包括以前走 ingress-nginx 的 `longhorn.corp.local`（2026-12-13 收敛）。下表「实测」列是 2026-12-15 的 `551-verify-gateway-api.sh` 结果。

| 系统 | 域名 | 后端（ns/svc:port） | 实测 |
| --- | --- | --- | --- |
| GitLab | `gitlab.corp.local` | `gateway/gitlab-host:80`（指宿主 192.168.200.12） | 302 → 登录页 |
| Jenkins | `jenkins.corp.local` | `jenkins/jenkins:80` → 8080 | 403（匿名禁访，正常） |
| Harbor | `harbor.corp.local` | `harbor/harbor:80` → 8080 | 200 |
| SonarQube | `sonar.corp.local` | `sonar/sonarqube:9000` | 200 |
| Artifactory | `artifactory.corp.local` | `artifactory/artifactory-router:8082` | 200 |
| ArgoCD | `argocd.corp.local` | `argocd/argocd-server:80` | 200 |
| Keycloak | `keycloak.corp.local` | `keycloak/keycloak:80` → 8080 | 302 → realm 登录 |
| phpLDAPadmin | `ldapadmin.corp.local` | `gateway/ldapadmin-host:8090`（指宿主） | 200 |
| OpenProject | `openproject.corp.local` | `openproject/openproject-web:80` → 8080 | 302 → /login |
| Nexus | `nexus.corp.local` | `nexus/nexus:8081` | 200 |
| Rancher | `rancher.corp.local` | `cattle-system/rancher:443`（https，经 auth-proxy TLS 转发） | 200（API root） |
| Jaeger | `jaeger.corp.local` | `tracing/jaeger-ui:16686` | 200 |
| Kiali | `kiali.corp.local` | `istio-system/kiali:20001` | 401（Basic Auth `monitoring`） |
| Prometheus | `prometheus.corp.local` | `monitoring/prometheus:9090` | 401（Basic Auth `monitoring`） |
| Alertmanager | `alertmanager.corp.local` | `monitoring/alertmanager:9093` | 401（同上） |
| Thanos | `thanos.corp.local` | `monitoring/thanos-query:10902` | 401（同上） |
| Grafana | `grafana.corp.local` | `monitoring/grafana:3000` | 302（不叠 Basic，Grafana 自己登录） |
| Kibana | `kibana.corp.local` | `elk/kibana:5601` | 401（Basic Auth） |
| Longhorn | `longhorn.corp.local` | `longhorn-system/longhorn-frontend:80` | 401（Basic Auth，Longhorn UI 本身无登录） |

401 不是故障——是 `auth-proxy` 对监控类域名做的统一 Basic Auth，用户名 `monitoring`，口令在 `.env` 的 `GATEWAY_BASIC_PASS`。

**改入口的唯一正确姿势**（仓库是唯一源）：

```bash
# 1. 只改仓库 manifests/gateway-api/ 下的清单（19 条路由分 31-公开 / 32-认证 两个文件）
# 2. 看差异，确认只动你要动的那几行
kubectl diff -f manifests/gateway-api/31-routes-public.yaml
# 3. 发布 + 19 站回归
python scripts\tools\ssh_exec.py --script scripts\gateway\550-apply-gateway-api.sh --timeout 300
python scripts\tools\ssh_exec.py --script scripts\gateway\551-verify-gateway-api.sh --timeout 300
```

> 路由改动**热生效**（xDS 推送，5–15 秒），不需要重启任何 Pod；只有改 `auth-proxy` 的 ConfigMap 才要 `rollout restart deploy/auth-proxy`。
> `manifests/gateway/` 是旧 nginx 方案，**已停用**，只用于回滚（`scripts/gateway/552-rollback-gateway-api.sh`）。

### 4.2 NodePort 已全部关闭（2026-12-12 收敛）

集群现在只有 **89 个 ClusterIP + 3 个 LoadBalancer，没有任何 NodePort**。原来 14 个 `3xxxx` 端口全部失效。

| 想干什么 | 现在怎么做 |
| --- | --- |
| 从工作站临时访问集群内服务 | `ssh -L 8080:<ClusterIP>:<port> root@192.168.200.12`，浏览器开 `http://localhost:8080` |
| 就在服务器上调试 | `kubectl -n <ns> port-forward svc/<name> 8080:<port>` |
| 确认某个老端口真关了 | `ssh root@192.168.200.12 "ss -lntp \| grep 30090"` → **无输出**才算关 |
| 确认集群没有 NodePort | `kubectl get svc -A \| awk '$3=="NodePort"'` → **无输出** |

唯一的对外 VIP（2026-12-15 收敛为 **1 个在役入口 + 1 个回滚态**）：

| VIP | 指向 | 用途 |
| --- | --- | --- |
| `192.168.200.210` | `Gateway/corp`（`corp-istio`） | **唯一在役入口**：19 个站点 + `maven-demo-{dev,prod}` |
| `192.168.200.213` | 旧 `gateway` Service（副本 0） | 仅回滚用，无 Ready 后端，不可访问 |
| ~~`192.168.200.200`~~ | ~~istio-ingressgateway~~ | **已回收**（2026-12-15）：maven-demo 已迁到 `.210` 的 HTTPRoute |
| ~~`192.168.200.201`~~ | ~~ingress-nginx~~ | **已卸载**（2026-12-15）：longhorn 已走 `.210` + Basic Auth |

为什么不留 NodePort 应急：NodePort 暴露 30000-32767 全段，绕过网关的 TLS、Basic Auth、Host 白名单，之前「ES 匿名可删索引」和一批扫描告警就是这么来的。应急请用 `port-forward`——它只在 SSH 会话内生效，断开自动回收。

**一个容易误判的地方**：`type=NodePort` 的 Service 确实归零了，但 3 个 LoadBalancer 默认会各自带一组**隐式 nodePort**（`allocateLoadBalancerNodePorts: true`），kube-proxy 里仍有 14 条 `KUBE-NODEPORTS` DNAT 规则：

| 归属 | 隐式 nodePort | 从 `192.168.200.12:<port>` 实测 |
| --- | --- | --- |
| `corp-istio`（旧 `gateway` 已 scale 0，svc 在 `.213`） | 以 `kubectl -n gateway get svc corp-istio -o yaml` 为准 | 301 / 404（404 = Host 不匹配） |
| `ingress-nginx` | 30780 / 30443 / 31972 | 404 / 404 / — |
| `istio-ingressgateway` | 31738 / 32092 / 30959 | 404 / 拒绝 / 404 |

也就是说「从节点 IP + 端口绕过域名」这条旁路**仍然存在**，只是范围从以前的 14 个组件端口缩到 3 个入口的 8 个端口。要彻底封掉，给这 3 个 Service 加 `spec.allocateLoadBalancerNodePorts: false` 即可（MetalLB 的 VIP 靠 ARP 通告，不依赖 nodePort，域名访问不受影响）。**当前未做这一步**。

### 4.3 宿主端口与 VIP

| 端口 / 地址 | 服务 | 说明 |
| --- | --- | --- |
| 22 | sshd | 运维入口（`ssh_exec.py`） |
| 80 | GitLab（内置 nginx） | Web、Git over HTTP、OIDC 回调 |
| 389 | OpenLDAP | Keycloak / Artifactory / 运维 |
| 8090 | phpLDAPadmin | 网页管账号 |
| 6443 | kube-apiserver | kubectl |
| 8095 | AI 研判网关（`aiops-gateway`） | **当前无监听**，见 [11. 已知缺口](#11-已知缺口) |
| ~~.200~~ | ~~MetalLB → istio-ingressgateway~~ | **已回收**（2026-12-15），maven-demo 迁到 `.210` |
| ~~.201~~ | ~~MetalLB → ingress-nginx~~ | **已卸载**（2026-12-15），longhorn 迁到 `.210` |
| .210 | MetalLB → `corp-istio`（`Gateway/corp`） | **主入口，19 个域名** |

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

逐步操作见 [`LDAP新增用户手册.md`](docs/20-入口与安全/openldap/06-排障/LDAP新增用户手册.md)，机制与权限矩阵见 [`OpenLDAP目录.md`](docs/20-入口与安全/openldap/08-设计/OpenLDAP目录.md)。

---

## 6. 凭据与安全

> **全域安全防护**见 [`docs/20-入口与安全/security/08-设计/全域安全防护方案.md`](docs/20-入口与安全/security/08-设计/全域安全防护方案.md)：34 个组件实测总账（NodePort 24 端口、ES 匿名可删索引、prod 无 mTLS、零备份）、六层架构、逐组件加固手册、P0 八项、六维巡检（当前基线 **5/120**）。
> 巡检一条命令：`bash scripts/security/110-security-audit.sh`（只读，支持 `--json`）。
>
> **全栈备份与恢复**见 [`docs/10-平台基础/backup/08-设计/全栈备份与恢复方案.md`](docs/10-平台基础/backup/08-设计/全栈备份与恢复方案.md)：15 个有状态组件的 RPO/RTO、分层备份（实测完整一份 **12G / 110s**，镜像层增量 **572K / 11s**）、6 个恢复场景、校验 21 项全过、临时库恢复演练（49 表/3 项目/47 仓库/82 制品）。
> 备份落在一块独立的 100G 盘上（`/dev/sde` → LVM → `/backup`，95G XFS），与系统盘物理分离。
> 备份一条命令：`bash scripts/backup/133-install-cron.sh`（装定时）或 `bash /root/bk/130.sh`（立即跑）。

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

审计结论与处置记录见 [`凭据与泄露审计.md`](docs/20-入口与安全/security/08-设计/凭据与泄露审计.md)。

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

### 6.3 改口令时必须同步的位置

| 改什么 | 必须同步 |
| --- | --- |
| Harbor admin 口令 | 无（CI 用 robot 账号） |
| Sonar 令牌 | GitLab 变量 `SONAR_TOKEN` + Jenkins 凭据 `sonar-token` |
| GitLab PAT | GitLab 变量 `GITLAB_PAT` + Jenkins 凭据 `gitlab-pat` + ArgoCD repo 凭据（`repo-demo-maven` / `repo-podinfo` / `gitlab-repo-creds`） |
| Grafana admin | Secret `monitoring/grafana-admin` → `kubectl -n monitoring rollout restart deploy/grafana`（env 注入，改完必须重启） |
| 入口 Basic Auth | 改 `ns gateway` 的 `gateway-basic-auth` → `rollout restart deploy/auth-proxy`（Gateway 与 19 条路由都不用动） |
| LDAP admin 口令 | `ns keycloak` 的 LDAP 联邦凭据 + Artifactory LDAP 配置 + `scripts/ldap/*` 的 `.env` |

完整台账（三处凭据全量审计、待收敛动作、轮换 SOP）见 [`CI凭据治理.md`](docs/30-交付流水线/jenkins/07-配置/CI凭据治理.md)。

---

## 7. 仓库结构与索引

### 7.1 目录

**九个一级目录，每个只干一件事。新文件先按这张表判断放哪，不要在根上新建目录。**

| 目录 | 放什么 | 会不会被运行时读到 |
| --- | --- | --- |
| `docs/` | 全部文档：00-规范 + 10~70 各域，27 个产品单元，217 篇正文 | 否 |
| `scripts/` | 运维脚本：38 个产品分组 / 682 个 + 索引 | **是**（本地执行） |
| `manifests/` | K8s 清单：19 个产品子目录 + `_archive/`（已下线对象） | **是**（apply / 部署脚本） |
| `gateway/` | **已停用**的旧 nginx 入口源（`nginx.conf` + 旧发布/漂移脚本 + 回归基线），仅回滚用。现行入口 = `manifests/gateway-api/` | 否（副本已为 0） |
| `pipeline/` | CI/CD 配置与模板：Jenkins 共享库、示例工程、GitLab overlay、脚手架 | 否（**push 到 GitLab 才生效**） |
| `apps/` | 应用源码：`otel-demo/` 三语言微服务 | 否（构建镜像用） |
| `artifacts/` | 已下载的制品包（验收样本） | 否 |
| `.githooks/` | pre-commit / pre-push 守卫（查明文凭据、查 md5） | **是**（git 钩子） |
| `.tmp/` | 本地工作区：一次性脚本、备份（已 gitignore，不入库） | 否 |

```
cicd/
├── README.md  .env  .env.example  .gitignore  corp-ca.crt
├── .githooks/                    pre-commit / pre-push 守卫
├── docs/                         文档：00-规范 / 10-平台基础 / 20-入口与安全 /
│                                 30-交付流水线 / 40-可观测 / 50-身份 / 60-中间件 / 70-关联与对接
├── scripts/                      38 个产品目录 / 680 个脚本 + README 索引
├── manifests/                    19 个产品清单 + README + _archive/
│   └── kustomize/                base + overlays{dev,test,staging,prod}（灰度实验，非现役）
├── gateway/                      【已停用】旧 nginx 入口源，仅回滚用
├── pipeline/
│   ├── jenkins/                  shared-library / demo-maven / hello-nexus
│   ├── gitlab-overlay/           .gitlab-ci.yml、ci/publish-artifact.sh、sonar-project.properties
│   └── templates/demo-maven/     新项目脚手架
├── apps/otel-demo/               api-gateway(Go) / order-service(Java) / payment-service(Python) / loadgen / k8s
└── artifacts/                    制品包验收样本 + README
```

历史变动：2026-12-14 把 `jenkins-pipeline/`、`repo-overlay/`、`ci-templates/` 合并成 `pipeline/`，`deploy/` 并入 `manifests/kustomize/`，4 个已下线对象的清单移入 `manifests/_archive/`。

### 7.2 文档索引（精选，全量 217 篇见 [`docs/README.md`](docs/README.md)）

| 分类 | 文档 | 一句话 |
| --- | --- | --- |
| 索引 | [`docs/README.md`](docs/README.md) | 7 个域、27 个产品单元、三张索引表（按服务/按环境/按类型）+ 审计记录 |
| 20-入口与安全 | [`GatewayAPI-迁移设计与决策.md`](docs/20-入口与安全/gateway/08-设计/GatewayAPI-迁移设计与决策.md) | 为什么从 nginx 换到 Gateway API、为什么选 Istio、认证为什么抽 auth-proxy |
| 20-入口与安全 | [`访问层与证书.md`](docs/20-入口与安全/gateway/08-设计/访问层与证书.md) | VIP + 内部 CA + 19 域名，客户端接入与证书轮换 |
| 10-平台基础 | [`CI-CD网络流量.md`](docs/10-平台基础/network/08-设计/CI-CD网络流量.md) | 一次 push 的 9 步链路与四层网络走向，排障五步 |
| 30-交付流水线 | [`CI-CD流水线.md`](docs/30-交付流水线/jenkins/08-设计/CI-CD流水线.md) | 4 个 stage 每一跳做什么、清单与踩坑 |
| 30-交付流水线 | [`GitOps与ArgoCD.md`](docs/30-交付流水线/argocd/08-设计/GitOps与ArgoCD.md) | `main`/`deploy` 分支模型、门禁、并发保护、回滚 |
| 30-交付流水线 | [`ArgoCD Helm部署.md`](docs/30-交付流水线/argocd/02-安装/ArgoCD-Helm部署.md) | Helm 化 Application、values 分层与同步策略 |
| 30-交付流水线 | [`ArgoCD 版本升级.md`](docs/30-交付流水线/argocd/04-升级/ArgoCD-3.6.6升级.md) | v3.5→v3.6 升级路径、CRD 兼容与回滚 |
| 30-交付流水线 | [`部署与回滚.md`](docs/30-交付流水线/release/06-排障/部署与回滚.md) | 从裸机到 GitLab×ArgoCD 跑通的全记录、拓扑与容量 |
| 30-交付流水线 | [`Jenkins部署.md`](docs/30-交付流水线/jenkins/02-安装/Jenkins部署.md) | Jenkins 部署、JCasC、OIDC 安全域、权限矩阵 |
| 30-交付流水线 | [`Jenkins流水线.md`](docs/30-交付流水线/jenkins/08-设计/Jenkins流水线.md) | Pipeline + Shared Library、stage 划分、构建排障表 |
| 30-交付流水线 | [`Jenkins主导CI-CD方案.md`](docs/30-交付流水线/jenkins/08-设计/Jenkins主导CI-CD方案.md) | 以 Jenkins 为唯一构建出口的完整方案与取舍 |
| 30-交付流水线 | [`Jenkins集成SonarQube.md`](docs/30-交付流水线/jenkins/07-配置/Jenkins集成SonarQube.md) | 插件级接入：JCasC 声明 → webhook 回调 → 质量门禁阻断 |
| 30-交付流水线 | [`Helm部署与八阶段流水线.md`](docs/30-交付流水线/jenkins/08-设计/Helm部署与八阶段流水线.md) | Helm chart 结构、8 阶段流水线、环境分层与审批 |
| 30-交付流水线 | [`Sonar与Artifactory.md`](docs/30-交付流水线/sonarqube/02-安装/Sonar与Artifactory.md) | 质量门禁 `cicd-gate`、制品上传与校验、故障速查 |
| 30-交付流水线 | [`JFrog制品库使用手册.md`](docs/30-交付流水线/artifactory/06-排障/JFrog制品库使用手册.md) | 仓库布局、上传下载、build-info 与清理策略 |
| 50-业务与组件 | [`OpenProject部署与集成.md`](docs/50-业务与组件/openproject/02-安装/OpenProject部署与集成.md) | PG + web/worker/cron 部署、四项集成与角色映射 |
| 30-交付流水线 | [`镜像与制品拉取.md`](docs/30-交付流水线/harbor/08-设计/镜像与制品拉取.md) | Harbor / Artifactory / Nexus 三处归档与拉取命令 |
| 30-交付流水线 | [`CI凭据治理.md`](docs/30-交付流水线/jenkins/07-配置/CI凭据治理.md) | 凭据审计、最小权限动作、轮换 SOP |
| 30-交付流水线 | [`流水线安全与构建监控.md`](docs/30-交付流水线/jenkins/08-设计/流水线安全与构建监控.md) | 构建凭证隔离、构建时长/成功率指标接入 |
| 20-入口与安全 | [`统一身份SSO-Keycloak.md`](docs/20-入口与安全/keycloak/08-设计/统一身份SSO-Keycloak.md) | realm/LDAP 联邦/OIDC client，逐服务对接与回滚 |
| 20-入口与安全 | [`OpenLDAP目录.md`](docs/20-入口与安全/openldap/08-设计/OpenLDAP目录.md) | 目录结构、组继承、权限矩阵、遗留条目清理 |
| 20-入口与安全 | [`LDAP新增用户手册.md`](docs/20-入口与安全/openldap/06-排障/LDAP新增用户手册.md) | 建号 → 入组 → 同步 → 验证 → 离职 |
| 40-可观测 | [`可观测性.md`](docs/40-可观测/design/08-设计/可观测性.md) | 组件与抓取矩阵、能力边界、黑盒探测 |
| 40-可观测 | [`告警规则体系.md`](docs/40-可观测/prometheus/07-配置/告警规则体系.md) | 67 条规则的判定逻辑、阈值依据与误报治理 |
| 40-可观测 | [`告警接入.md`](docs/40-可观测/alertmanager/02-安装/告警接入.md) | 路由/分组/抑制、钉钉加签接入与 errcode 排障 |
| 40-可观测 | [`Grafana看板体系.md`](docs/40-可观测/grafana/08-设计/Grafana看板体系.md) | 12 张看板职责、provisioning 机制、首页全局筛选 |
| 40-可观测 | [`OpenTelemetry可观测性.md`](docs/40-可观测/otel/08-设计/OpenTelemetry可观测性.md) | Collector 拓扑、OTLP 接入、资源属性规范 |
| 40-可观测 | [`OpenTelemetry微服务实战.md`](docs/40-可观测/otel/08-设计/OpenTelemetry微服务实战.md) | 三语言微服务的埋点、跨服务 trace 与 RED 指标 |
| 40-可观测 | [`Prometheus改造Thanos长期存储.md`](docs/40-可观测/thanos/02-安装/Prometheus改造Thanos长期存储.md) | sidecar→MinIO→store→query→compactor 与回滚 |
| 40-可观测 | [`AI告警研判.md`](docs/40-可观测/alertmanager/07-配置/AI告警研判.md) | Ollama + 宿主网关：告警旁路研判、日志归因、模型坑 |
| 30-交付流水线 | [`Nexus制品仓库.md`](docs/30-交付流水线/nexus/02-安装/Nexus制品仓库.md) | 仓库创建、Maven settings、proxy/release 策略 |
| 50-业务与组件 | [`Rancher部署与汉化.md`](docs/50-业务与组件/rancher/02-安装/Rancher部署与汉化.md) | Helm 安装、证书、汉化与 Fleet 接入 |
| 50-业务与组件 | [`Rancher使用手册.md`](docs/50-业务与组件/rancher/06-排障/Rancher使用手册.md) | 集群导入、项目/角色、应用商店与日常操作 |
| 40-可观测 | [`Jaeger分布式追踪.md`](docs/40-可观测/jaeger/02-安装/Jaeger分布式追踪.md) | Badger 存储、OTLP 接收、UI 检索与采样 |
| 10-平台基础 | [`节点磁盘扩容与容器存储迁移.md`](docs/10-平台基础/storage/06-排障/节点磁盘扩容与容器存储迁移.md) | 加盘 → LVM → containerd 目录迁移的完整步骤 |
| 20-入口与安全 | [`凭据与泄露审计.md`](docs/20-入口与安全/security/08-设计/凭据与泄露审计.md) | 扫描处置、暴露面、钩子、匿名化、轮换优先级 |
| 30-交付流水线 | [`发布冻结与基线操作手册.md`](docs/30-交付流水线/release/06-排障/发布冻结与基线操作手册.md) | 冻结/解冻/打基线/回滚 4 条命令 + 例外通道 |
| 60-服务网格 | [`Istio服务网格.md`](docs/60-服务网格/istio/02-安装/Istio服务网格.md) | 安装、注入、mTLS、路由/灰度/故障注入验证 |
| 60-服务网格 | [`Istio服务网格手册.md`](docs/60-服务网格/istio/06-排障/Istio服务网格手册.md) | 日常操作：VirtualService/DestinationRule/Gateway 模板 |

### 7.3 manifests（19 个产品子目录，126 个文件，全量见 [`manifests/README.md`](manifests/README.md)）

| 目录 | 文件 | 内容 |
| --- | --- | --- |
| `monitoring/` | 34 | Prometheus / Alertmanager / 规则 / blackbox / Grafana 看板 / OTel / Thanos（Loki、Tempo 的清单还在但已 0 副本） |
| `_archive/` | 16 | 已下线对象（podinfo / webapp / demo-app / rollouts）的历史清单，**不要 apply** |
| `jenkins/` | 13 | JCasC、RBAC、agent、共享库、SMTP、webhook |
| `istio/` | 12 | istiod、ingressgateway、PeerAuth、VirtualService、DestinationRule |
| `kustomize/` | 9 | base + overlays，Argo Rollouts 灰度实验，**非现役** |
| `argocd/` `argocd-zh/` | 5 / 3 | 安装与 app 定义；中文代理覆盖层 |
| `elk/` `gateway-api/` | 5 / 6 | ES/Kibana/Filebeat/Logstash；Gateway + auth-proxy + 3 个路由文件 + CRD（`gateway/` 旧 nginx 已停用） |
| `hpa/` `openproject/` `tracing/` | 3 / 3 / 3 | 扩缩容、OpenProject、Jaeger |
| `artifactory/` `keycloak/` `nexus/` `sonar/` | 各 2 | 组件基础清单 |
| `harbor/` `infra/` `otel-sidecar/` | 各 1 | Harbor values、基础设施杂项、OTel sidecar 模板 |
| 根目录 | 4 | `argocd-install.yaml`、`calico.yaml`、`gitlab.rb`、`kubeadm-config.yaml` |

### 7.4 scripts（38 个分组 / 682 个脚本，全量见 [`scripts/README.md`](scripts/README.md)）

`gateway/` 157、`monitoring/` 91、`jenkins/` 84、`mysql-ha/` 42（方案已弃用，留档）、`observability/` 37、`sonar-jfrog/` 24、`pipeline/` 23、`argocd/` 18、`istio/` 16、`ldap/` 14、`ci/` 14、`backup/` 13、`elk/` 13、`harbor/` 11、`runner/` 11、`k8s/` 11、`gitops/` 11、`gitlab/` 10、`keycloak/` 10、`openproject/` 9、`otel-sidecar/` 7、`verify/` 7、`secrets/` 6、`hpa/` 5、`tools/` 5、`nexus/` 4、`security/` 4、`app/` 4、`tracing/` 3、`docs/` 3、`maintenance/` 3、`aiops/` 3、`otel-demo/` 3、`rancher/` 2、`jfrog/` `ops/` `healthcheck/` `probe/` 各 1。

**按产品目录找，不要按文件名前的数字找**——那串数字是历史执行批次号，不代表调用顺序。

### 7.5 其他代码目录

- `apps/otel-demo/`：34 个文件。`api-gateway`（Go + `otelhttp`）、`order-service`（Java + `opentelemetry-javaagent.jar`）、`payment-service`（Python 自动埋点）、`loadgen/load.py`、`k8s/`（namespace/redis/payment/order/api-gateway 五段）。
- `pipeline/jenkins/`：1360 个文件。`demo-maven/`（Maven 工程 + `Jenkinsfile` 12 阶段 + `helm/maven-demo` chart）、`hello-nexus/`（1312 文件，早期 Nexus 链路验证，查历史用）、`shared-library/`（`vars/` 12 个阶段步骤）。
- `pipeline/gitlab-overlay/`：`.gitlab-ci.yml`、`ci/publish-artifact.sh`、`sonar-project.properties`——要 push 到 GitLab 项目仓库才生效，MR 流水线靠这套。
- `gateway/`（**已停用**）：旧 nginx 方案的源，副本 0，仅回滚用。**现行入口在 `manifests/gateway-api/`**（`10-gateway.yaml` + `20-auth-proxy.yaml` + `30/31/32` 三个路由文件），改入口只改那里，改完 `kubectl diff` 应为空。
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
# 环境总览（节点 + Pod 数 + ArgoCD 应用）
python scripts\tools\ssh_exec.py "kubectl get nodes"
python scripts\tools\ssh_exec.py --script scripts\monitoring\730-quick-stat.sh --timeout 120

# 入口：19 个域名逐条比对基线 + 老 NodePort 是否真关 + Service 类型统计
python scripts\tools\ssh_exec.py --script scripts\gateway\551-verify-gateway-api.sh --timeout 240

# 业务可用性 + 真实 trace（otel-demo 只有 ClusterIP，必须走脚本，不要直接 curl 端口）
python scripts\tools\ssh_exec.py --script scripts\otel-demo\10-checkout-smoke.sh --timeout 120

# LDAP 现状（12 条目 / 5 组）
python scripts\tools\ssh_exec.py --script scripts\sonar-jfrog\1120-ldap-dump.sh --timeout 90

# CI 凭据审计（GitLab 变量 vs K8s Secret vs Jenkins 凭据）
python scripts\tools\ssh_exec.py --script scripts\ci\600-audit-credentials.sh --timeout 200
```

四条自检脚本都写了「看到什么算成功」，照输出判断即可，不用记数字。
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
| 入口（`Gateway/corp` → `corp-istio`） | 19 个域名全断；已无 NodePort 可绕，只能用 `kubectl port-forward` 临时进 |
| Istio istiod | 已有 sidecar 保持最后配置，新 Pod 注入失败 |

一句话：**LDAP/Keycloak 是「人」的单点，Harbor 是「镜像」的单点，GitLab 是「变更」的单点，gateway 是「入口」的单点**。

---

## 9. 容量与资源

### 9.1 磁盘

| 挂载点 | 容量 | 已用 | 用途 |
| --- | --- | --- | --- |
| `/`（`rlm-root`） | 64G | 42G（67%） | 系统、GitLab、`/data` |
| `/var/lib/containerd`（独立盘 `sdb`） | 100G | 47G（47%） | 镜像与容器层 |
| `/home`（`rlm-home`） | 31G | 637M（3%） | 用户目录 |

`/data` 合计 20G，前几位：`harbor` 15G、`jenkins` 985M、`mysql-ha` 805M、`backups` 793M、`thanos` 471M、`artifactory` 466M、`sonarqube` 406M、`monitoring` 268M。

> 容器存储已从根盘迁到独立 100G 数据盘（`/var/lib/containerd`），根盘压力从 82% 降到 67%。扩容与迁移过程见 [`节点磁盘扩容与容器存储迁移.md`](docs/10-平台基础/storage/06-排障/节点磁盘扩容与容器存储迁移.md)。

### 9.2 内存与 CPU

- 宿主 31 GiB，已用约 25 GiB（含 6.7 GiB buff/cache），可用 6.4 GiB。
- 内存 Top：`artifactory` 2.5 GiB、`sonarqube` 2.3 GiB、`kube-apiserver` 2.0 GiB、`openproject-web` 1.3 GiB、`rancher` 1.1 GiB、`nexus` 1.0 GiB、`jenkins` 986 MiB、`prometheus` 872 MiB。
- CPU 请求 11.46 核（71%），限制 68.1 核（**425%，严重超卖**）；内存请求 20.1 GiB（56%），限制 62.0 GiB（173%）。请求水位已到 71%，再加组件前先看这里。
- Pod 密度 114 / 250（46%），`PodDensityHigh` 已解除——2026-12-12 把 `kubelet maxPods` 从 110 调到 250。

### 9.3 存储

18 个 PVC 分两类：

- **手工 static PV（17 个）**：`local-*` / `*-pv` 命名，绑 `/data` 下的 hostPath，SC 为空。Harbor（registry 30Gi）、Sonar、Artifactory、Jenkins、Keycloak、OpenProject、Nexus 都在这套上（Loki 已停用，其卷仍绑着）。迁移节点需同步 `/data`。
- **Longhorn 动态卷（1 个）**：`tracing/jaeger-badger` 5Gi，SC `longhorn`（默认 SC，replica 3）。单节点下 3 副本无处分片，卷状态 `degraded`——单节点环境应把 `default-replica-count` 调为 1。

---

## 10. 版本矩阵

| 组件 | 版本 |
| --- | --- |
| 操作系统 / 硬件 | Rocky Linux 10.2（Red Quartz），16 核 / 31 GiB / 内核 6.12，单机 |
| Kubernetes | v1.32.13（kubeadm 单节点；containerd v2.4.2、Calico v3.32.3、CoreDNS v1.11.3、metrics-server v0.7.2） |
| GitLab CE | 19.6.1（Omnibus RPM，宿主 `:80`） |
| GitLab Runner | 19.6.1（shell executor + podman，`concurrency=1`） |
| Harbor | v2.15.4（Helm，`harbor.corp.local`，Trivy 已开） |
| ArgoCD | v3.6.6（Dex v2.46.0、Redis 8.10.1、中文代理 `argocd-zh-proxy`） |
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
| 监控栈 | Prometheus v2.55.1、Alertmanager v0.27.0、kube-state-metrics 2.14.0、node-exporter v1.8.1、blackbox-exporter v0.25.0、Grafana **11.3.0**、Kiali v2.36.0 |
| 日志 / 链路 | **ELK 8.15.3**（ES + Kibana + Logstash + Filebeat，`ns elk`）；**Jaeger v2.23.0**（`ns tracing`，OTLP 后端）；OTel Collector contrib 0.160.0（只做链路）；Loki 3.2.1 / Tempo 2.6.1 已缩容 0 |
| 长期存储 | Thanos v0.36.1（query/store/compactor）+ MinIO |
| 网关 | nginx 1.27-alpine（ConfigMap 驱动，2 副本） |
| 业务应用 | maven-demo `1.0.66-1125220f4d83`（prod-app / maven-gitops-dev / maven-gitops-test），dev-app 保留 `1.0.64` 与 `1.0.65` 做 Istio 灰度对比；otel-demo 三语言 `1.0.0` |
| AI 研判 | Ollama 0.33.2（Windows 宿主）+ `qwen2.5:7b-instruct` / `deepseek-r1:8b` / `bge-m3`；aiops-gateway（宿主 systemd `:8095`，**当前未运行**） |

---

## 11. 已知缺口

按影响面排序。1–12 条为 2026-12-10 基线，13–16 条为 2026-12-14 复测新增。

1. ~~**告警最后一跳断了（最高优先级）**~~ **已修（2026-12-12）**：`route.receiver` 从从未部署的 `aiops`（`192.168.200.12:8095`，无监听 + token 未替换）改到 `dingtalk-ops` → `dingtalk-bridge.monitoring:8080`，实测钉钉 `errcode=0` + 邮件到达。`aiops` 定义保留但不再被引用。
2. ~~**两个入口域名是死的**~~ **已修（2026-12-12）**：`podinfo` / `webapp` 的网关 server 段、证书 SAN、`/etc/hosts`、CoreDNS zone、blackbox 探测目标全部摘除，`EntryProbeFailed` 随之恢复。
3. ~~**仓库与集群配置漂移**~~ **已收敛（2026-12-13）**：网关改为「仓库 `gateway/nginx.conf` 为唯一源 → `scripts/gateway/448-gen-configmap.sh` 生成 ConfigMap 段 → `apply.sh` 发布」，集群 CM 反向漂移由 `gateway/drift-check.sh` 检测（漂移 exit 1）。现在 19 个域名与基线 `expected-status.tsv` 一一对应。
4. **单节点全栈，无高可用**：控制面、GitLab、Harbor、Keycloak、Prometheus 全单实例；节点重启即全站中断。Pod 密度原为 110/110（撞 `max-pods`），2026-12-12 已把 kubelet `maxPods` 调到 250（当前 114 个 Pod，占用 46%）。
5. **存储双轨且 Longhorn 未收敛**：17 个 PVC 仍绑 `local-*` hostPath PV（迁移节点要同步 `/data`），只有 Jaeger 用了 Longhorn；且单节点下 Longhorn 默认 3 副本导致卷 `degraded`，应把 `default-replica-count` 改为 1。
6. **备份只有目录，没有调度证据**：`/data/backups` 793M，但未见 CronJob / systemd timer 在做定期备份，更没做过恢复演练。这是单节点环境下最该补的一项。
7. **GitLab CI 链路运行态下线**：`root/podinfo` 的 `deploy` 分支、Runner、`pipeline/gitlab-overlay/.gitlab-ci.yml` 都在，但容器侧无负载、ArgoCD 无对应 Application。当前实际发版走 Jenkins + Helm。
8. **LDAP 目录有越权遗留**：Base 下直接建了 `cn=test` 组（不在 `ou=groups`），`cn=gao fei` 的 DN 含空格，另有一个中文名条目编码异常。经 Keycloak 会带出非预期组。清理步骤见 [`OpenLDAP目录.md`](docs/20-入口与安全/openldap/08-设计/OpenLDAP目录.md) 2.3。
9. **Artifactory OSS 限制**：无 OIDC、无 REST 建仓、无法按仓库授权（`/api/security/*` 返回 Pro-only），只能继续用 `admin` + LDAP 直连。
10. **TLS 只到入口层**：客户端到 VIP 是 https，集群内部仍是明文（Pod 间 http、LDAP 389）。另外 Alertmanager 的 SMTP 仍是 `smtp.example.com` 占位，即使把默认 receiver 切到 `email-ops` 也发不出去。
11. **监控自身无 HA 且保留期短**：Prometheus 单副本、`retention.time=1w`（186687 条序列），历史靠 Thanos 转存 MinIO；Prometheus 挂掉期间指标不落盘。
12. **Grafana 仍是本地 admin 登录**：未见 OIDC 配置，与其余 5 个系统的 Keycloak 统一登录不一致；`sonar.forceAuthentication=true` 导致匿名 API 一律 401，自动化脚本需带 token。
13. **28 个 Pod 的镜像地址还指着已关闭的 NodePort**：`192.168.200.12:30090/...`（原来的 Harbor NodePort，现在 30090 已关）仍在 28 个 Pod 的 `image` 里——artifactory 两个、maven-demo 系列四个、ELK 四个、gateway 两个、keycloak 两个、metrics-server、metallb 两个、alertmanager、~~wechat-bridge~~（2026-12-14 已删除）、nexus、Jaeger、openldap。现在能跑是因为 containerd 配了 registry 别名（`192.168.200.12:30090` → `harbor.corp.local`）兜底，**但这是技术债**：别名一丢、或镜像只存在于旧地址，就 `ImagePullBackOff`。整改动作：把这些 Deployment 的 image 前缀批量换成 `harbor.corp.local/`，别名仅作过渡保留。
14. **Elasticsearch 关着认证**：`manifests/elk/10-elasticsearch.yaml` 里 `xpack.security.enabled: "false"`、`enrollment.enabled: "false"`，匿名即可读写删除。因为 ES 只有 ClusterIP（`10.111.116.16:9200`，那个叫 `elasticsearch-nodeport` 的 Service 类型其实是 ClusterIP）且 NodePort 已全关，风险被收敛到「集群内可达」——比之前 30090 暴露时小得多，但仍意味着**任何能进集群的 Pod 都能删索引**。要开认证需同步改 Logstash/Filebeat/Kibana/Grafana 四处连接串。
15. **Loki / Tempo 是 0 副本的存量**：`deployment.apps/loki`、`deployment.apps/tempo` 还在（0/0），Service 已删，ConfigMap `loki-config` / `loki-rules` / `tempo-config` 也在，Jaeger 的 badger PVC 仍占着 Longhorn 5Gi。要么彻底删掉（干净），要么保留清单当回滚预案（现状），别让新人误以为日志链路还在这两条上。
16. **3 个 LoadBalancer 仍带隐式 nodePort**：详见 4.2 末段，14 条 `KUBE-NODEPORTS` 规则还在，`IP:3xxxx` 旁路理论可达。要彻底封掉需给这 3 个 Service 加 `spec.allocateLoadBalancerNodePorts: false`（有 1~2 秒规则重建抖动，域名访问不受影响）。**当前未做，等确认。**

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
9. （Loki 已停用，仅重新启用时适用）**Loki 流选择器不允许空匹配**：Grafana 变量 `allValue` 要写 `.+`（不能是 `.*`），否则报 `queries require at least one regexp or equality matcher`。标签用 OTel 命名：`k8s_namespace_name` / `k8s_pod_name` / `k8s_container_name`，**不是** `namespace`。
10. **节点变量必须 join `node_uname_info`**：`node_uname_info` 的 `instance` 是 `node-exporter.monitoring.svc.cluster.local:9100` 而不是 IP，直接按 `$node` 过滤选节点不生效，得写 `* on(instance) group_left(nodename) node_uname_info{nodename=~"$node"}`。
11. **集群变量不要用 `label_values(up, cluster)`**：会多出假值（如 `ISPN`），用 `label_values(kube_node_info, cluster)`。
12. **LDAP 组成员变更后要重新登录**：各系统靠登录时的 `memberOf` / `groups` 刷新；GitLab CE 无 LDAP 组同步，组权限由 `ldap-gitlab-sync.timer` + API 赋权。
13. **istio sidecar 证书剩余时间偏短是正常的**：sidecar TTL 24h、过半即轮换，实测剩余 0.6~1 天。告警阈值必须用秒级（`< 3600`），不能用「小于 3 天」。
14. **CPU 节流率单看比率会误报**：节点上几十毫核的容器也能算出 80%+ 节流率，判定要叠加「用量 > 0.2 核」守卫。
15. **`deepseek-r1:8b` 的 thinking 会吃掉 token 预算**：`num_predict<=1000` 时常全用于思考、`content` 为空，且 `think:false` 无效；AI 研判默认用 `qwen2.5:7b-instruct`。

> 文档维护约定：新增/停用任何组件，先改本文件「现状快照 / 部署形态 / 入口表 / 版本矩阵」，再同步对应 `docs/` 正文，最后跑一次 `python scripts\secrets\scan.py` 与断链检查。详细索引与阅读顺序见 [`docs/README.md`](docs/README.md)。
