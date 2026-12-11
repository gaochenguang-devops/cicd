# 文档索引（docs/）

本目录按**看问题的角度**分七类共 **39 篇正文**，不按组件平铺。命名规则：`编号-主题` 只用于**目录名**，文件名用中文、以「是什么」而非「哪个组件」命名；跨文档引用统一写 `docs/分类/文件名.md`。

> 全部内容来自现场实测（`kubectl` / `systemctl` / 各服务 API / 一次真实发版），不是设计稿。凡标注「不要再试」的，是已经踩过并确认做不通的路。
>
> **2026-12-11 做过一次全量整理**：删掉 8 篇描述对象已消失的文档（清单与判据见文末「本轮整理」），修正保留文档里所有过期的规模数字，重写本索引。文档里的数字是**当天快照**，权威现状一律以根 [`README.md`](../README.md) §2 为准。

## 30 分钟上手顺序

1. 根 [`README.md`](../README.md)「服务全景」+「凭据总表」—— 先知道有哪些系统、谁能登、口令在哪；
2. [`04-可观测与告警/可观测性.md`](04-可观测与告警/可观测性.md) —— 39 个 target / 12 组 69 条规则 / 13 张看板的家底，以及**当前告警发不出去**的断点在哪；
3. [`02-流水线与交付/Jenkins主导CI-CD方案.md`](02-流水线与交付/Jenkins主导CI-CD方案.md) —— **现役主链路**：GitLab 拉码 → Jenkins 构建 → Harbor → Helm chart 仓 → ArgoCD 同步；
4. [`01-入口与网络/CI-CD网络流量.md`](01-入口与网络/CI-CD网络流量.md) 与 [`访问层与证书.md`](01-入口与网络/访问层与证书.md) —— 18 个域名经 `192.168.200.210` 怎么进来、证书谁签；
5. 其余按需查。

> **一条重要前提**：老的 GitLab CI 链路（push → GitLab Runner → 写 `deploy` 分支 → ArgoCD）**当前跑不起来** —— GitLab 容器已不存在，宿主机 `podman ps -a` 只剩 `openldap` / `phpldapadmin`。相关的四篇（`CI-CD流水线` / `GitOps与ArgoCD` / `部署与回滚` / `CI-CD网络流量`）保留作设计与历史实测记录，开头都加了运行态提示。ArgoCD 侧仍在工作（`maven-helm-dev` / `maven-helm-test` 均 Synced/Healthy）。

---

## 01-入口与网络（怎么进来、流量怎么走）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [访问层与证书](01-入口与网络/访问层与证书.md) | MetalLB VIP `192.168.200.210` + 内部 CA 通配符证书 + nginx 边缘网关，**18 个** `*.corp.local` 域名（16 正常 / 2 个 502） | 新机器接不进来、证书报错、要加域名 |
| [CI-CD网络流量](01-入口与网络/CI-CD网络流量.md) | 主干 9 步链路 + Jenkins 独立链路 + 四层流量（名称解析 / 入口 / 应用 baseURL / 镜像进出）+ 排障五步。**GitLab 侧已下线**，流量模型仍适用 | 问"一次提交到底走到哪了""为什么拉不到镜像" |

## 02-流水线与交付（代码怎么变成线上 Pod）

现役链路是 **Jenkins 主导**（前 5 篇）；末尾几篇是老的 GitLab CI 链路，保留作历史记录。

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [Jenkins部署](02-流水线与交付/Jenkins部署.md) | Jenkins 2.592 单节点部署、JCasC（目录模式 + reload 零重启）、PVC、OIDC 安全域、GitLab webhook 与 dev/test/main/tag 发布策略 | Jenkins 起不来、改 JCasC、push 不触发、tag 不出构建 |
| [Jenkins流水线](02-流水线与交付/Jenkins流水线.md) | Pipeline + Shared Library（maven-demo，含 Artifactory 与 Nexus 双制品发布 + 按环境部署 + prod 邮件审批） | 改共享库、加 Jenkins 任务、调审批 |
| [Helm部署与八阶段流水线](02-流水线与交付/Helm部署与八阶段流水线.md) | Helm 接管部署后的 8 阶段（参数校验/拉码/Nexus 打包/Sonar 门禁/发 jar/取 jar 打镜像/审批/helm 部署），含 adopt、agent 镜像塞 helm、回滚与 9 条报错对照 | 改 chart、发版、helm 报 forbidden/immutable |
| [Jenkins集成SonarQube](02-流水线与交付/Jenkins集成SonarQube.md) | 插件级接入：JCasC 声明 Sonar 服务 → `/sonarqube-webhook/` 回调 → `waitForQualityGate` 阻断；绿/红/回绿三段实测、8 条报错对照 | 改扫描、门禁不生效、webhook 403 |
| [Jenkins主导CI-CD方案](02-流水线与交付/Jenkins主导CI-CD方案.md) | **现役方案**：GitLab 拉码 → Jenkins 构建 → 按环境部署，与 GitLab CI 方案的取舍对比 | 想知道"现在到底怎么发版" |
| [ArgoCD Helm部署](02-流水线与交付/ArgoCD%20Helm部署.md) | ArgoCD 直接读 `demo-maven` 的 chart 渲染部署：`valueFiles` + `parameters` 分层、selfHeal 实测 10 秒拉回副本、复制 harbor-regcred 的双重 base64 坑、AppProject `sourceRepos` 硬限制、`fullnameOverride` 导致 chart 不能复用 | 要让 ArgoCD 管 chart、报 repo not permitted、镜像拉不下来 |
| [ArgoCD 版本升级](02-流水线与交付/ArgoCD%20版本升级.md) | v3.5.9 → v3.6.6：`install.yaml` 会静默吃掉 `policy.csv`（786 字节 → 0）的坑与剥离方案、必须 `--server-side` 的原因；并用 HTTP 状态码（405/415/404）判定 ApplicationSet **UI 无删除按钮是前端未实现** | 想升级 ArgoCD、升级后 SSO 用户全废、想删 ApplicationSet 找不到按钮 |
| [流水线安全与构建监控](02-流水线与交付/流水线安全与构建监控.md) | Harbor Trivy 漏洞扫描（含离线库托管到 Harbor）+ Jenkins 构建指标接入 Prometheus / Grafana | 扫描报 Error、构建指标不上图 |
| [Sonar与Artifactory](02-流水线与交付/Sonar与Artifactory.md) | 代码扫描门禁与制品归档的部署、CI 接入、凭据口径；§11 制品库实际用途盘账、§12 界面中文化方案 | 质量门禁不通过、制品找不到、想把界面变中文 |
| [JFrog制品库使用手册](02-流水线与交付/JFrog制品库使用手册.md) | 傻瓜式上手：登录、找/下/传、读 build-info、建仓库、权限天花板、命令小抄、8 条故障对照、备份清理 | 第一次用 Artifactory、要取某个版本的包 |
| [镜像与制品拉取](02-流水线与交付/镜像与制品拉取.md) | 镜像从 Harbor 进集群的两条路（域名 https / IP 名 containerd 别名） | 拉私有镜像失败、`no basic auth credentials` |
| [CI凭据治理](02-流水线与交付/CI凭据治理.md) | 方案 A 定义、GitLab 变量 / K8s Secret / Jenkins 凭据全量审计、4 项待收敛、轮换 SOP | 加流水线权限、口令轮换 |
| [OpenProject部署与集成](02-流水线与交付/OpenProject部署与集成.md) | 工单系统 OpenProject 15 社区版：PG+memcached+web/worker/cron、LDAP 登录、Jenkins 回写工单、LDAP 组→项目角色同步（每小时 cron）；并固化 KC SSO/组同步/GitLab 原生集成属企业版的边界 | 要工单系统、要构建结果落到工单、要权限跟着 LDAP 走 |
| [CI-CD流水线](02-流水线与交付/CI-CD流水线.md) | *（GitLab 侧已下线）* Harbor + GitLab Runner：构建 → 门禁 → 推镜像 → 写 deploy 分支 | 复跑老链路、理解 GitLab CI 写法 |
| [GitOps与ArgoCD](02-流水线与交付/GitOps与ArgoCD.md) | *（GitLab 侧已下线）* 清单与源码分家（`main` / `deploy`）、四道门禁、ArgoCD 自动同步与回滚 | 理解 GitOps 分支模型、回头看当时的设计 |
| [部署与回滚](02-流水线与交付/部署与回滚.md) | *（GitLab 侧已下线）* 从裸机到 GitLab×ArgoCD 跑通的第一阶段全记录 | 重建环境、补装组件 |

## 03-身份与账号（一套账号登所有系统）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [统一身份SSO-Keycloak](03-身份与账号/统一身份SSO-Keycloak.md) | OpenLDAP → Keycloak（realm `corp`）→ 6 个系统 OIDC 对接，含 `redirect_uri` 与"用户已存在"两类故障的完整修法 | SSO 登录报错、加新系统接 SSO |
| [OpenLDAP目录](03-身份与账号/OpenLDAP目录.md) | `dc=corp,dc=local` 的目录结构、5 个组（platform-admins / devops / developers / qa / users）、overlay 与管理界面 | 改组织架构、查账号归属 |
| [LDAP新增用户手册](03-身份与账号/LDAP新增用户手册.md) | 加一个用户要动的 5 处（LDAP → Keycloak → GitLab → Jenkins 权限 → 业务系统角色） | 新人入职 |

## 04-可观测与告警（出问题怎么发现、通知给谁）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [可观测性](04-可观测与告警/可观测性.md) | Prometheus / ksm / node-exporter / Alertmanager / Grafana / blackbox 总览：**39 个 target（22 job）、12 组 69 条规则、13 张看板**；含"为什么不用 kube-prometheus-stack"与当前告警出口断点 | 加抓取目标、看板空、容量告警 |
| [告警规则体系](04-可观测与告警/告警规则体系.md) | **12 组 69 条规则全量重建**：三条设计原则、每组管什么、14 条阈值的物理依据、旧版 7 条失效规则怎么清、改规则的 6 步校验 | 加/调规则、规则不触发、告警没进群 |
| [告警接入](04-可观测与告警/告警接入.md) | 链路设计（规则 → AM 路由/分组/抑制 → bridge → 钉钉+邮件）、钉钉加签 4 步、9 类 errcode 排障 | 要接新通道、查钉钉 errcode |
| [企业微信告警接入教程](04-可观测与告警/企业微信告警接入教程.md) | 复用 `wechat-bridge`：建机器人 → 写 Secret → 重启桥 → 加 AM 路由 → 端到端验证，附排障与回滚 | 要把 critical 告警接进企业微信群 |
| [Grafana看板体系](04-可观测与告警/Grafana看板体系.md) | **13 张看板**各自负责什么 + 首页全局筛选（数据源/集群/节点/命名空间四层变量）：节点变量为什么必须 join `node_uname_info`、Loki 为什么不能用 `.*`、741KB 的 CM 为什么不能用 `kubectl apply` | 加看板、筛选不生效、面板 No data |
| [AI告警研判](04-可观测与告警/AI告警研判.md) | 本机 Ollama + 宿主 systemd 网关：Alertmanager 旁路研判、日志同步研判、模型选型坑与实测数据。**网关当前 inactive** | 要做降噪/日志归因、重启网关、排查空返回 |
| [Prometheus改造Thanos长期存储](04-可观测与告警/Prometheus改造Thanos长期存储.md) | sidecar→MinIO→store→query→compactor 全链路改造：6 个坑的报错对照、隔离验证、容量与保留策略、回滚 5 分钟 | 要 30 天以上历史、全局查询、对象存储归档 |
| [OpenTelemetry可观测性](04-可观测与告警/OpenTelemetry可观测性.md) | OTel Collector 0.160 DaemonSet + Loki 3.2.1 单体：指标与日志入库、7 个坑的报错对照、PromQL / LogQL 速查 | 想知道哪个 Pod 吃资源、要检索历史日志、给应用接 OTLP |
| [OpenTelemetry微服务实战](04-可观测与告警/OpenTelemetry微服务实战.md) | **真实三语言微服务链路**：Go → Java(`-javaagent`) → Python → Redis，一条 trace 14 span / 3 服务 / 7 层；三种埋点范式对照、压测实测（QPS 44.4 / P50 135ms / 5xx=0）、用 402 拒付 trace 演示 30 秒定位故障、9 个真实坑 | 要给应用接埋点、看不懂 trace 瀑布图、面试讲 APM 落地 |

## 05-组件与测试（每个东西是干嘛的、怎么验）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [Nexus制品仓库](05-组件与测试/Nexus制品仓库.md) | Maven 依赖源：单副本部署、LDAP 相对 DN 认证、共享库 `publishToNexus`、10 条踩坑对照（EULA 403 / 415 / Invalid mavenPath…） | 加 Maven 依赖源、CI 推制品、Nexus 报错 |
| [节点磁盘扩容与容器存储迁移](05-组件与测试/节点磁盘扩容与容器存储迁移.md) | 根分区 85% → 55% 的实测：新盘挂 `/var/lib/containerd`、在线预拷+停机切换、pause 镜像本地编译、Harbor 组件镜像被 GC 的循环依赖修法 | 磁盘告警、DiskPressure、节点换盘 |
| [Rancher部署与汉化](05-组件与测试/Rancher部署与汉化.md) | v2.13.3 装在本集群：Ingress host 不能是 IP → NodePort → `gateway` 反代成 `https://rancher.corp.local`；2.13 起 Dashboard 从 `releases.rancher.com` 动态加载，纯内网会白屏 → 331 个文件同源提供；汉化在 `userpreference.data.locale` 且 i18n 不读浏览器语言；subPath 挂载改了必须重建 Pod | 要装 Rancher、点开白屏转圈、界面改不了中文 |
| [Rancher使用手册](05-组件与测试/Rancher使用手册.md) | 装好之后怎么用：15 章 + 17 张实测截图。语言坑（cookie `R_LOCALE`）、界面骨架、五分钟实战、三套入口别混（gateway / ingress-nginx / Istio）、权限两层模型、14 条故障对照 | 第一次用 Rancher、要教同事、排查 Pod 异常 |
| [Jaeger分布式追踪](05-组件与测试/Jaeger分布式追踪.md) | v2.23.0 单副本 + Badger + Longhorn 5Gi：v1 参数在 v2 全失效、`badger.ephemeral` 默认 true 会写 `/tmp`、uid 10001 与卷属主冲突、`Recreate` 策略、distroless 无 sh；空载 8m/70Mi，冷启动 22ms | 要装链路追踪、查慢接口、想打通 trace↔log |

## 06-安全与发布（能不能公开、公开前要做什么）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [凭据与泄露审计](06-安全与发布/凭据与泄露审计.md) | 两轮扫描发现的 6 类明文残留与处置、仍然存在的内部信息暴露面、误提交后的清理与轮换优先级 | 上传 GitHub 前、怀疑泄露、轮换口令 |
| [发布冻结与基线操作手册](06-安全与发布/发布冻结与基线操作手册.md) | 傻瓜式：冻结/解冻/打基线/回到基线 4 条命令 + 4 个脚本；冻结挡回滚的实测证据、例外通道 4 步走、报错对照表 | 大促冻结、值班回滚、交接给新人 |

## 08-服务网格（流量怎么管、加密怎么强制）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [Istio服务网格](08-服务网格/Istio服务网格.md) | Istio 1.31.5 落地：版本为什么从 1.32.1 降下来（IST0142）、注入用删 Pod 不用 rollout restart、STRICT mTLS 三方对照、v1/v2 灰度 80/20→82/18 实测、故障注入/超时/重试的真实行为（重试不换桶）、15 条报错对照 | 装网格、接业务、做灰度、mTLS 打不开 |
| [Istio服务网格手册](08-服务网格/Istio服务网格手册.md) | **教学型完整手册**（2.6k 行）：原理层讲透控制面/数据面、iptables 劫持、15001/15006/15020、xDS 五类协议、SPIFFE 与 mTLS 握手、路由匹配顺序；安装层讲版本门禁与逐项解读；教程层按场景给完整 YAML + 实测结果，附 22 条报错对照与术语表 | 系统学网格原理、从零装一遍、按场景查配置、给团队培训 |

---

## 本轮整理（2026-12-11）

### 删掉的 8 篇

判据只有一条：**文档描述的对象在集群里已经不存在，或者文档的结论已经被别的文档完整覆盖**。留着的每一条都是错的，比没有更糟。

| 删掉的 | 判据 |
| --- | --- |
| `01-入口与网络/生产架构与改造路线.md` | 里面 P0~P3 的改造项（Ingress+TLS、告警、Trivy、Loki+Grafana）全部已完成，留着会让人以为还没做；剩余差距由根 README §11 承担 |
| `05-组件与测试/组件清单.md` | 标题还写「七套系统」，实际 20+ 组件；职责边界已被根 README §3.2 完整覆盖 |
| `05-组件与测试/验收测试用例.md` | 整篇是 podinfo × ArgoCD 的交互测试与 4 stage 链路实测，podinfo 已无负载、ArgoCD 无对应 Application，用例无法复跑 |
| `05-组件与测试/Gerrit实操练习手册.md` | Gerrit 容器已删除（`podman ps -a` 只剩 openldap / phpldapadmin），460 行讲一个不存在的服务 |
| `06-安全与发布/ArgoCD四环境隔离与灰度落地.md` | 实测 AppProject 只剩 `default`、无 ApplicationSet、无 Rollout 实例，描述的配置已整体回退 |
| `07-mysql/MySQL双节点高可用方案设计.md` | 命名空间 `mysql-ha` 已删除、mysql 相关 PV 为 0 |
| `07-mysql/K8s单机验证环境.md` | 同上，验证环境已不存在 |
| `07-mysql/ha-agent工程化改造.md` | 同上；整个 `07` 目录一并移除，只剩 `/data/mysql-ha` 805M 数据残留待清 |

以上都能用 git 历史找回（`git log --diff-filter=D -- docs/07-mysql`）。

### 修正过的过时数字

| 项目 | 旧写法 | 现值（2026-12-11 实测） |
| --- | --- | --- |
| 文档篇数 | 45 篇 / 八类 | **39 篇 / 七类** |
| 机器规格 | `8C/16G`、`8C/22G`、`8C/31.5G`、`8C 32.9GB` | **16 核 / 31 GiB** |
| 根盘 | 64G 用 52G（82%） | **64G 用 44G（69%）**，容器层已迁独立 100G 盘 |
| Prometheus target | 13 / 21 / 25 / 26 / 30（多处不一致） | **39 个 target / 22 个 job，全 up** |
| 告警规则 | 27 条 6 组 / 32 条 7 组 | **12 组 69 条** |
| Grafana 看板 | 4 张官方看板；CM 531KB | **13 张；CM 741KB** |
| Pod 数 | 49 个 | **104 个**（上限 110，密度 96%） |
| 入口域名 | 14 个（部分写 13 / 15 / 16） | **18 个**（16 正常 / 2 个 502） |
| 黑盒探测 | 13 / 14 混用 | **13 条** |

`82% / 18%`（Istio 灰度权重）不是过期数字，是那次实测的流量比例，保留。

### 仍然悬着、需要决策的三件事

1. **告警出口断了**：Alertmanager 的 `route.receiver=aiops` 指向 `192.168.200.12:8095`，网关 `inactive`、端口无监听，当前 5 条告警（含 2 条 critical）发不出去。三个选择：拉起 `aiops-gateway`、切 `wechat-ops`、切 `email-ops`。
2. **两个 502 域名**：`podinfo.corp.local` / `webapp.corp.local` 后端工作负载已删，网关与证书里还留着。是修服务还是从网关摘掉，未定。
3. **网关配置漂移**：`manifests/gateway/20-nginx-config.yaml` 是 14 段，集群 CM 是 18 段，仓库没跟上集群。

---

## 维护约定

| 约定 | 说明 |
| --- | --- |
| 新增文档 | 先归到已有 7 类；确实开新类再用新编号，不要建"其他 / misc" |
| 命名 | 中文、说清"是什么"，不超过 12 个字；不要用版本号或日期做文件名 |
| 引用 | 一律写 `docs/分类/文件名.md`（正斜杠），不要写绝对路径 |
| 数字 | 改完清单/脚本，同步改对应文档的"现状"行。**当前硬指标：18 域名 / 39 target / 12 组 69 条 / 13 张看板 / 104 Pod / 16 核 31 GiB**，别留旧值 |
| 删文档 | 删之前先确认"对象是否还存在"（`kubectl get`、`podman ps`、`systemctl status`），并把判据写进下面的审计记录 |
| 凭据 | **一律不写明文**：文档写 `${VAR}`、清单写 `${VAR}`（envsubst）、脚本写 `__VAR__`（`python scripts/secrets/render.py` 渲染）；真实值只放根目录 `.env`（不入库），新增变量同步补到 `.env.example` |
| 截图与日志 | 只贴可复现的命令与关键输出，不贴整屏截图 |

> 根目录 [`README.md`](../README.md) 是总入口（服务全景、端口、凭据、常用命令、已知缺口）；本文件只负责"文档怎么找"。

---

## 凭据占位约定

| 载体 | 写法 | 怎么变回真实值 |
| --- | --- | --- |
| 文档（本目录 / 根 README） | `${HARBOR_ADMIN_PASS}` | `set -a; source .env; set +a` 后用 `envsubst` 或直接读环境变量 |
| `manifests/*.yaml` | `${KEYCLOAK_ADMIN_PASS}` 等 | `envsubst < xx.yaml \| kubectl apply -f -`，或 `python scripts/secrets/render.py xx.yaml --out rendered/xx.yaml` |
| `scripts/**/*.sh` | `__KEYCLOAK_ADMIN_PASS__` 等 | `python scripts/secrets/render.py scripts/xx.sh --out rendered/xx.sh`（Windows/Linux 通用）；Linux 也可 `bash scripts/secrets/render.sh` |

新增/改口令的流程：改 `.env` → 改 `.env.example`（同名键）→ 改服务端 Secret → 文档里的变量名不用动（除非新增）。
漏了哪个变量：`python scripts/secrets/render.py --check --quiet` 会逐条报 `[missing]` 并以 3 退出；运行时会留下 `__XXX__` 字样，一眼可见。

---

## 审计记录

> 本表是**历史记录**，每行里的数字都是当天的快照，不代表现状；权威现状见根 README §2 与本文件顶部。

| 2026-11-27 | 全量事实比对（K8s 对象 / 域名 / 抓取目标 / 规则 / 凭据 / LDAP / 端口 / 容量） | 域名数 12→13、规则 6→18、目标 6→21、`8C/16G→8C/22G`、盘 45G/72%→52G/82%、Pod 46→49；SSO 与访问表的 Harbor 回调/地址改成 https；「external URL 未做」移入已完成；Jenkins 接 Sonar/Artifactory 的「未接」标记已关闭；补监控组件到部署清单；**同时发现 `30-prometheus.yaml` 与线上 CM 不一致（三个 job 被冲掉），已补回清单并恢复 21 target** |
| 2026-11-30 | 目录与命名整理 + 数字校准 | 06 目录两篇去掉 `08-`/`09-` 编号前缀（与"文件名用中文、不编号"约定对齐）：`08-argocd-multienv-gitops.md → ArgoCD四环境隔离与灰度落地.md`、`09-发布冻结与基线操作手册.md → 发布冻结与基线操作手册.md`，同步改索引与 H1；按线上 CM 实测把规则数从"20 条/5 组"校正为 **27 条/6 组**（新增 `corp-mysql-ha` 组 7 条），涉及本索引、`告警接入.md`、`可观测性.md`；新增《Jenkins集成SonarQube》并把《Jenkins流水线》2.2 节的"插件没装"更正为"已装 + 插件级接入" |
| 2026-12-01 | Jenkins 2.592 + 告警治理 + Kubernetes Cloud | 周版 2.592（jdk25）升级与弃用插件清理；JCasC 改 `oic` / `gitSource` / `entries+group`；新增 K8s Cloud，控制器 0 执行器，构建改跑 `maven` 标签 Pod agent（镜像 `library/jenkins-agent:jdk21-maven-kubectl`）；镜像构建从 Jib 改为仓库内 Dockerfile + Kaniko（`library/kaniko-executor:v1.23.2-shell`），构建 #39 SUCCESS 55s |
| 2026-12-01 | Jenkins 生产审批 + push 触发 + JCasC 目录化 | ⑦ 生产审批改共享库 `productionApproval`（HTML 邮件 + `${BUILD_URL}input/` + `submitter: platform-admins` + 240 min，结果邮件）；装 `gitlab-plugin` 打通 push 即构建（`tag_push_events` 需显式打开），dev/test 直发、main/tag 走审批（实测 #50/#51/#52/#55）；JCasC 由单文件 `jenkins-casc-full.yaml` 拆为 `manifests/jenkins/casc/` 目录模式 + `apply-casc.sh` reload 零重启（两次实证 `RESTARTS=0`） |
| 2026-12-01 | 新增《JFrog制品库使用手册》 | 傻瓜式全流程（登录/找/下/传/读 build-info/建仓库/权限天花板/命令小抄/故障表/备份清理）；补 Artifactory 用途盘账（92 个二进制 48.55 MB）与界面中文化方案（官方无中文包，交付 `scripts/jfrog/artifactory-zh.user.js`） |
| 2026-12-01 | 部署 OpenProject 社区版并完成集成 | 单节点新增 openproject 命名空间（PG16 + memcached + web/worker/cron，本地 PV 5Gi/4Gi）；网关加 openproject.corp.local；LDAP 认证源 corp-ldap（首次登录自动建号，实测 dev01 成功）；服务账号 svc-jenkins + API token 入 JCasC（openproject-token）；共享库新增 notifyOpenProject（curl 回写，规避未装 httpRequest、Host 校验 400、HTTPS 308 三坑），自检任务 op-notify-test3 回写 #37 成功；530-ldap-group-sync.py 补 LDAP 组同步；实测 EnterpriseToken 证明 OIDC/组同步/GitLab 集成为企业版 |
| 2026-12-01 | OpenProject 组→项目角色映射与定时同步 | 新增 540-map-groups-to-roles.py + ldap-group-roles.json（组作 principal，demo 项目 5 组入角色：platform-admins=项目管理员，devops/developers/qa=成员，test=阅读者）；sync-groups.sh 串联 530+540，550-install-cron.sh 装每小时任务，凭据落 /root/.op-sync.env(600)、日志 /var/log/openproject-sync.log；实测 dev01 无直接成员记录仍继承「成员」 |
| 2026-12-02 | Nexus Maven 仓库落地 + 节点磁盘扩容 | 新增 100G `/dev/sdb` 整盘挂 `/var/lib/containerd`，`/` 85%→55%、DiskPressure 消失；Nexus 部署并经网关 `nexus.corp.local` 暴露（16 个域名）；Jenkins 共享库新增 `publishToNexus`，业务流水线加第 ⑦ 阶段（原 ⑦⑧⑨ 顺延为 ⑧⑨⑩），`maven-demo-pipeline #61` SUCCESS 发布 `com/corp/maven-demo/1.0.61-1649d6bd59f0`；LDAP 权限改用「角色 id = LDAP 组名」映射（dev01 201 / qa01 403 实测），删除 3 条本地影子账号；新增《Nexus制品仓库》《节点磁盘扩容与容器存储迁移》 |
| 2026-12-08 | Trivy 漏洞库改为离线导入 | 查明库停在 12-02 的真因：`dbRepository` 首位 `mirror.gcr.io` 不可达、ghcr.io blob 仅 84 KB/s，而扫描超时 5 分钟永远下不完；新增 `scripts/harbor/70-trivy-db-offline.sh`（16 线程 Range 下载 + sha256 校验 + 停扫描器换库），实测 151 MB 用 215 s；导入后 `UpdatedAt` 12-02→12-07，重扫 1.0.61 从 `Error`(94 s) 变 `Success`(6 s) |
| 2026-12-08 | 漏洞库托管到 Harbor | 新增 `scripts/harbor/71-push-db-artifact.py`，用 registry v2 API 把两个库推成 OCI artifact：`trivy/trivy-db:2`（151 MB，`...trivy.db.layer.v1.tar+gzip`）与 `trivy/trivy-java-db:1`（1013 MB，`...trivy.javadb.layer.v1.tar+gzip`，mediaType 不同，写错 trivy 找不到 layer）；values 改为 `insecure=true`、`skipUpdate=false`、两个源都指内网；实测主库 16 s 拉回 1.9 GB（外网 84 KB/s、内网 9.4 MB/s），Java 库 966 MiB 用 23 s，移走本地库后扫描仍 `Success` 11 s |
| 2026-12-09 | maven-demo 改为 Helm 部署，流水线收到 8 阶段 | 新增 `helm/maven-demo` chart（`fullnameOverride` 保住不可变的 selector）、`settings.xml`（`mirrorOf=*` 走 Nexus）、`Dockerfile.runtime`（只 COPY 制品 jar）；共享库新增 `fetchArtifact`/`helmDeploy`、`mavenPackage` 支持 `settingsFile` 并核对依赖来源；基础设施侧 `ci-deployer` 补 secrets+delete、存量 Deployment/Service 手工 adopt（3.16 无 `--take-ownership`）、agent 镜像加 helm（`manifests/jenkins/agent/Containerfile`）；`#64`(dev)/`#65`(test) SUCCESS，80.9 s / 50.8 s，test 首次接管 revision 1；`#66` 停在生产审批。新增 `scripts/jenkins/393~398` 六个脚本与本篇文档 |
| 2026-12-10 | 部署 OpenTelemetry，补齐日志可观测 | `60-otel-collector.yaml`（Collector 0.160 DaemonSet + hostNetwork + 两个 Service）+ `61-loki.yaml`（Loki 3.2.1 单体 + 10Gi hostPath PV + 72h 保留）；`30-prometheus.yaml` 加 `otel-collector` job（dns_sd 抓 :8889），`51-grafana.yaml` 加 `loki-main` 数据源；新增 7 面板看板 `otel-infra`。实测 2606 条序列 / 65 个指标族、12 个命名空间日志入库；新增 `scripts/monitoring/620~623` 与《OpenTelemetry可观测性》 |
| 2026-12-10 | 修复 Grafana 全空 + 统一 cluster 标签 | 两个根因：①**系统时钟慢 36.5 小时**（`chronyc tracking` 报 `131439.5 seconds slow`，`makestep 1.0 3` 开机后不再跳变），样本时间戳落后导致所有看板按真实时间查询为空 —— `chronyc makestep` + `hwclock --systohc` 修复，跳变后证书/readyz/Pod 全部复查正常；②`node_cpu_seconds_total` 等标准指标**没有 `cluster` 标签**，官方 `k8s_views_global` 的 `job` 变量按 cluster 过滤取不到值，查询被拼成 `job="()"` —— 给 12 个抓取 job 统一加 `relabel_configs: cluster=corp-single-node`，Keycloak 的 `cluster=ISPN` 用 `labeldrop` 丢弃；OTel 指标因样本自带 cluster 出现双份序列，`otel-collector` job 加 `honor_labels: true` 解决（`count(k8s_pod_memory_working_set_bytes)` 138→69）。当前 **26 target（24 up，2 个已下线的 mysql-ha）**，`621` 增加时钟检查、新增 `623-diagnose-no-data.sh` |
| 2026-12-10 | 安装 Istio 1.31.5 并接入 maven-demo | 版本从 1.32.1 降到 **1.31.5**（1.32.1 的 `x precheck` 报 IST0142，要求 K8s ≥1.33）；`istiod` + `istio-ingressgateway` 各 1 副本，网关 VIP `192.168.200.200`，安装 5 s；`dev-app` 打 `istio-injection=enabled` 后**删 Pod**重建（不用 rollout restart，避免与 ArgoCD selfHeal 比对），`maven-demo` 两容器 Ready、证书 ACTIVE、4 类 xDS 同步；下发 **STRICT** 后节点直连 `HTTP 000`、`test-app` 跨命名空间 `Connection reset`、mesh 内正常；灰度用 `canary-group` 共有标签 + 独立 selector 起 v2（1.0.65），实测 80/20→**82/18**、50/50→**47/53**；故障注入 `500 FI fault_filter_abort` 生效，但**重试不换桶**（50% 坏后端 57%→54% 无改善），抖动后端 20% 失败靠 `attempts=4` 从 **162/200 提到 200/200**；Prometheus 新增 `istio-mesh`/`istio-istiod` job（需补 pods RBAC，且必须按 `sidecar.istio.io/status` 过滤，否则 otel-collector/istiod 被抓必 404），Grafana 加 10 面板看板；当前 **30 target（28 up）**；新增 `scripts/istio/800~805` 与《Istio服务网格》 |
| 2026-12-10 | 新增《Istio服务网格手册》并补四组用法实测 | 在实施记录之外补一份**教学型完整手册**（2.6k 行，原理/安装/教程三段）。为让教程有实证，新做四组验证：**网关暴露**（`Gateway` + `VS` 指向 maven-demo，`curl 192.168.200.200` 三次全 200，网关侧日志 `outbound` 证明它自己也走 mTLS）；**Header 路由**（`x-user-type: beta` → v2，20/20 稳定命中，普通用户走 v1）；**流量镜像**（`mirrorPercentage: 100`，客户端 20 次全 v1 响应，v2 影子收到 20 条）；**路径授权**（`DENY /admin*` → `/` 200、`/admin` 与 `/admin/users` 均 403），并发现 `DENY` 只写 HTTP 属性会连带拒同工作负载的 TCP 端口（官方 warning，需显式写 `operation.ports`）。实验后恢复 100% v1 并删除临时策略，网关配置保留。`docs/README.md` 篇数 38→39 |
| 2026-12-10 | ArgoCD 直接用 demo-maven 的 Helm chart 部署 | 新增 Application `maven-helm-dev`（project `default`，源 `demo-maven.git` 的 `helm/maven-demo`，`values-dev.yaml` + `parameters` 覆盖 `image.tag`/`managedBy`），首次同步 **25 s** 到 Synced/Healthy，渲染出 `Service` + `Deployment` 两个资源；`managed-by` 标签从 `jenkins` 变 `argocd` 证明参数生效；selfHeal 实测**改副本数 3 → 10 s 拉回 1**、**删 Service → 5 s 重建**；版本升级 `1.0.64 → 1.0.66` 约 **20 s** 滚动完成，响应体 `version` 字段同步变化，幂等重跑 5 s 收敛。四个坑：①复制 `harbor-regcred` 时 `--from-literal` 会二次 base64（`invalid character 'e'`），且镜像有缓存时不会暴露，换新 tag 才炸；②四个 `plat-*` AppProject 的 `sourceRepos` 只允许 `cicd-demo.git`，必须用 `default`；③chart 的 `fullnameOverride: maven-demo` 写死，只能一个命名空间一份；④`dev-app` 配额已 **3900m/4000m**，加不下 Pod。**`dev-app` 的 maven-demo 完全未动**，仍由 Jenkins helm release 管理，Istio 灰度与 mTLS 保持原样；新环境落在 `maven-gitops`。新增 `manifests/argocd/40-application-helm.yaml`、`scripts/argocd/240-argocd-helm-deploy.sh` 与《ArgoCD Helm部署》 |
| 2026-12-10 | 部署 Rancher v2.13.3 并完成本地化与汉化 | **版本只能选 2.13**：2.14 起移除 K8s 1.32（本集群 1.32.13），`rancher-stable` 里能拉到的最新 2.13 是 2.13.3。依赖侧先把 Helm 3.16.4 升到 **3.19.0**（2.12+ 硬要求 ≥3.18），补装 ingress-nginx 4.15.1（NodePort 30780/30443）与 cert-manager 1.21.3。**安装四次才成**：①`hostname=IP` 触发 `must be a DNS name, not an IP`；②失败后 release 变 `failed`，需 `helm uninstall --no-hooks` 清理；③改 NodePort 时 `disableHTTP=true` 撞上 chart schema `at '/ingress/servicePort': value must be 443`（**即使 ingress 已禁用也会校验**）；④补 `ingress.servicePort=443` 后通过，`443:32118`。**最关键的发现在于架构变化**：2.13 的 Dashboard 不在镜像里，`ui-dashboard-index` 指向 `releases.rancher.com` —— 浏览器不能出网就是白屏。本地化方案否掉了"另起 nginx"（http 会混合内容拦截；换端口则 `/v3` 打到错误 origin），改为把 **331 个文件 / 14 MB**（主包 2 个 + 按需分包 **155 个** + 字体 20 + 图片 151）挂进容器 `/usr/share/rancher/ui/assets/local-dashboard/` 做同源提供，三处改写：`index.html` 绝对 URL→相对、主包 `publicPath`→`/assets/local-dashboard/`、入口改名 `ui.html`（`index.html` 会被 301 到 `./`）。**汉化三个误解逐一排除**：镜像里 `zh-hans.js` 是 `IntlPolyfill` 日期数据不是 UI 文案（真文案 `translations/zh-hans.json` 365854 字节）；Dashboard 只打包 `en-us`+`zh-hans`；i18n `init` 只读 `prefs/get("locale")`，**不读 `navigator.language`**，所以中文浏览器打开仍是英文。正解是 `PUT /v1/userpreferences/user-4ldtv` `{"data":{"locale":"zh-hans"}}`（`user` 对象根本没有 `language` 字段，`PATCH` 该端点返回 `PermissionDenied`）。另修 `server-url`：`PUT /v3/settings/server-url` 返回 `MethodNotAllow`，只能改 Deployment 的 `CATTLE_SERVER_URL` env 为带 32118。实测 Pod **596Mi / 12m**。新增 `scripts/rancher/250~251` 与《Rancher部署与汉化》；篇数 41→42 |
| 2026-12-10 | Rancher 接入 gateway 反代，改用 `https://rancher.corp.local` | 入口从 `IP:32118` 换成域名，走 `gateway` 命名空间的 nginx（**不是 Istio**，VIP `192.168.200.210`，443）。插一个 server 块，与其它 14 站的三点差异：`proxy_pass https://`（Rancher `disableHTTP=true` 只讲 TLS）、`proxy_ssl_server_name on`（dynamiclistener 按 SNI 选证书）、`proxy_ssl_verify off`（后端自签 `CN=dynamic`），并 `read_timeout 600s` 供 `/v3/subscribe`。**最大的坑**：`nginx.conf` 是 **subPath 挂载，永不热更新** —— ConfigMap 已 12719 字节，Pod 内连续 90 秒仍 11570 字节，`nginx -s reload` 返回成功但用的还是旧配置；必须 `rollout restart`。**验证时的误判点**：`/healthz` 返回 200 是假的（`default_server` 里也有），要认根路径 `/`：421=落到兜底段、200=新段生效。Rancher 侧两处：`server-url` 只能 patch Deployment 的 `CATTLE_SERVER_URL`（settings API 写保护，返回 `MethodNotAllow`），用 `--type=strategic` 保住 dashboard 挂载；`ui-dashboard-index` 改域名否则登录后白屏。客户端还要 hosts（`rancher.corp.local` 被公网 DNS 污染到 `28.0.0.187`）+ 导入 `/root/gateway-tls/ca.crt`（`CORP Internal CA`，通配符 SAN 已覆盖，无需签新证书）；`curl` 报 `CRYPT_E_NO_REVOCATION_CHECK` 是吊销检查问题不是信任链问题，加 `--ssl-no-revoke`。改后 15 站点回归无变化，`/v3/clusters` 仍 `local/active`，`{"locale":"zh-hans"}` 保留。新增 `scripts/gateway/544~545` |
| 2026-12-10 | 新增《Rancher使用手册》（面向使用者，非部署） | 装好之后怎么用，15 章 + 17 张界面实测截图。写之前用 CDP 真登录进去把每个菜单的路由和文案都核对了一遍，纠正了三处凭印象会写错的地方：①**语言不在账号里**——`userpreference.data.locale` 存了也不生效，Dashboard 实际读浏览器 cookie `R_LOCALE`（`asCookie:true`），换浏览器就回英文，这也是之前"改了 API 但界面还是英文"的真正原因；②**Service 创建不是"第 4 层负载均衡"**，实际是 5 张类型卡片 `IP`/`EN`/`H`/`LB`/`NP`；③**Rancher 权限不是标准 RBAC**，`kubectl get clusterrole` 里只有 `cluster-owner`，没有 `cluster-member`，授权只能走界面或 `clusterroletemplatebindings` 这类 CRD。另记录了两处真实界面细节：Pod 容器操作菜单只有 `Execute Shell`/`View Logs` 两项且是英文（中文包未覆盖），日志面板的「筛选」是前端过滤不是全文搜索。含 5 分钟实战主线、巡检四件事、坏状态对照、三套入口辨析（gateway/ingress-nginx/Istio）、权限两层模型、多集群导入、任务速查表、14 条故障对照、7 条认知坑。篇数 42→43 |
| 2026-12-10 | ArgoCD 升级 v3.5.9 → v3.6.6，并判定 ApplicationSet 删除按钮缺失原因 | 起因是 Web UI 上找不到 ApplicationSet 的删除按钮。**判定链三层**：①`can-i applicationsets/delete/*/*` 返回 `yes`（注意 subresource 必须双段，写单段 `*` 会得到假阴性 no）；②用不存在的名字发 `DELETE /api/v1/applicationsets/__probe__` 返回 **404**（端点通，对象不存在），不带 Content-Type 时是 **415**（受理 DELETE 只是缺头），而 `PATCH`/`PUT` 同一路径都是 **405**（后端根本没实现修改）——对比 `405`/`415`/`404` 即可判定"方法有没有、端点通不通"；③v3.6.6 的 release notes 无任何 ApplicationSet UI 新增能力，官方功能清单始终只有列表/资源树/状态栏/侧滑面板四项，管理途径明确写 CLI 与 kubectl。**结论：DELETE 能力真实存在，UI 纯粹没画按钮。** 升级过程：v3.6.5 只打 tag 未发布（Go base image 缺 `linux/ppc64le`），故 v3.6.3 后直接跳 v3.6.6，两次 apply 各 **57 个对象 / 40 s**，滚动 **60 s** 收敛。**踩到最危险的一坑**：`install.yaml` 内置三个 CM 的空默认值，直接 apply 把 `argocd-rbac-cm` 的 `policy.csv` 从 **786 字节打成 0**、`scopes` 清空、两处 `log.level` 丢失——Web 照常能登、admin 照常能用，只有 SSO 用户会莫名全废。修复方案是 apply 前用 Python 按 `kind: ConfigMap` + 名字剥离 `argocd-cm`/`argocd-rbac-cm`/`argocd-cmd-params-cm` 三段，apply 后再做字节数兜底校验。升级后 8 个 CRD 全在、5 个 AppProject、3 个 repo secret、`argocd-server` ClusterIP 仍是 `10.101.14.25`（中文层 nginx 硬编码它，未变故继续 200）。4 个 Application 状态逐行一致。新增 `scripts/argocd/241-argocd-upgrade.sh`（check/plan/apply/verify/rollback，自动剥离 CM + 兜底恢复）与 `242-applicationset-manage.sh`（list/show/children/impact/preserve/delete，删除前强制影响预演），以及《ArgoCD 版本升级》。脚本两个已修 bug：`grep -v` 全过滤返回 1 配合 `pipefail` 会掐断流程；找子 Application 不能用 label（本环境无 `application-set-name` label），必须读 `ownerReferences`，否则 impact 输出空列表误导人 |
| 2026-12-10 | 部署 Jaeger v2.23.0，补齐链路追踪 | **版本选 v2.23.0**：v1 已停止演进，v2 本质是预装了 `jaeger_storage`/`jaeger_query` 扩展的 OTel Collector 发行版，v1 的 `--storage.type=badger --badger.directory-key=` 那套参数在 v2 全部失效，配置改成 yaml（`extensions.jaeger_storage` + `exporters.jaeger_storage_exporter`）；Jaeger Operator 已 EOL，故走裸 Deployment 单副本 all-in-one（Badger 是嵌入式库单写者，拆三组件也共享不了存储）。镜像转存 Harbor `library/jaeger:2.23.0`（123MB，digest `d8dac2a2`），`crictl pull` 验证 containerd 可拉。**四个实测坑**：①`badger.ephemeral` 默认 `true`，会把数据 `MkdirTemp` 到 `/tmp/badger<随机数>`，重启即丢且日志无异常 —— 显式 `ephemeral: false` 后日志才出现 `"Dir":"/badger/keys"`；②镜像 `Config.User=10001:10001` 而 Longhorn 新卷属主 root → `Cannot write pid file "/badger/keys/LOCK" err: permission denied`，initContainer chown + `fsGroup: 10001` 双保险；③Badger 用 `LOCK` 文件独占，`RollingUpdate` 新 Pod 抢锁必崩（`Cannot acquire directory lock`），`strategy` 必须 `Recreate`；④`otel/opentelemetry-collector-contrib` 是 distroless **没有 sh**，所有 `kubectl exec` 验证手段失效，只能从宿主机打 hostNetwork 的 4318。**接现有 Collector**：pipelines 补 `traces: [otlp] → [memory_limiter,k8sattributes,batch] → [otlp/jaeger]`，`tls.insecure` 必写、`sending_queue.queue_size=5000` 兜住 Jaeger 重启窗口；接之前先起临时 Pod 跑 `otelcol validate`，但临时 Pod 必须照抄 `/hostfs`、`/var/log/pods` 挂载和 `K8S_NODE_NAME` 环境变量，否则 `invalid root_path` 和 `Either field "value" must be specified` 两类假错会拦住你（另记一笔：未加引号的 heredoc 里写 `${env:...}` 会被 shell 展开，`set -u` 下直接 `env: unbound variable`）。**资源**：节点 CPU requests 已 90%，压到 requests `200m/512Mi`、limits `500m/1Gi`，实测空载 **8m / 70Mi**，部署后节点 92%。**持久化实证**：`rollout restart` 后原 trace 仍可查，冷启动到 `Everything is ready` 仅 **22ms**（LSM 只回放 WAL）。**入口**：主 Service 走 ClusterIP（避免 NodePort 把 6 个内部端口捅到宿主机），另拆 `jaeger-ui` 只暴露 `30686`；域名 `https://jaeger.corp.local` 走 gateway，`nginx -t` 自检 Pod 必须挂齐 conf/tls/auth 三个卷否则报证书文件不存在。**已知限制**：Badger 不提供 dependency store，System Architecture 页恒为 `No service dependencies found`（`/api/dependencies` 返 200 但 `data:[]`），要拓扑得换 ES/Cassandra。新增 `manifests/tracing/00~20`、`scripts/tracing/631`（check/install/verify/status/uninstall）、`scripts/gateway/632`、`scripts/tracing/633`（apply/verify/rollback）、`634`（check/apply/verify/rollback）与《Jaeger分布式追踪》；篇数 43→44 |
| 2026-12-10 | 建真实三语言微服务打通 OTel 链路 | **不再是灌假 span，而是真项目**：Go `api-gateway`（otelhttp 中间件 + 手工 span）→ Java `order-service`（`-javaagent` 零代码）→ Python `payment-service`（自动 instrumentation + 手工 span）→ Redis，一条 trace **14 span / 3 服务 / Depth 7**，三种语言各自贡献可辨认的颜色块。**选三语言而非单语言**，是因为三种埋点范式正好覆盖"新写/存量/脚本"三类接入诉求，单语言证明不了 OTel 的跨语言价值。**CPU 是硬约束**：节点 requests 已 92%，MySQL 装不下，改用 Redis 兼做订单存储与幂等键（`GET`/`SETEX` 在 trace 里同样是清晰的 DB 类 span，教学效果一致），四组件 requests 合计仅 **400m/896Mi**。**踩到的九个坑**：①Go `ctx, span := tracer.Start(ctx,...)` 后 ctx 未再使用 → `declared and not used: ctx` 编译失败；②**三语言 endpoint 格式不一致**，Go 的 `WithEndpoint` 不能带 `http://`（`too many colons in address`），Python/Java 必须带；③javaagent 的 `OTEL_METRICS_EXPORTER`/`OTEL_LOGS_EXPORTER` 默认会另推一份指标日志，与现成 Prometheus/Loki 重复，必须显式 `none`；④**Jaeger v2 的 `/api/v3/traces` 返回 OTLP JSON**（`{"result":{"resourceSpans":[]}}`），用 v1 的 `.data|length` 得 0，极易误判成"链路没通"；⑤v1 搜索接口 `/api/traces?service=` 直接 404，只有 `/api/traces/<id>` 可用；⑥NodePort 30080 被 argocd-server 占，且**apply 失败时 Deployment 已建成、只有 Service 失败**，Pod Running 不代表能访问；⑦CRLF 会毁掉 Dockerfile 续行，而 `grep -lU $'\r'` 经 PowerShell 转义后会误报全部命中，改用 `file` 判断；⑧**最隐蔽的一个**——压测固定 user_id 会命中 order-service 的 5 分钟幂等缓存，链路从 14 span 缩到 8 span，必须随机 user_id 才压得出深度链路；⑨jq 不支持 `\xNN` 转义。**验证数据**：150 请求 / QPS 44.4 / 90% 成功 / 8% 402 拒付（代码 `DECLINE_RATE=0.10`）/ P50 135ms / P99 235ms / **5xx=0**；首单 1588ms 是 JVM 冷启动+连接池建连，做基线必须丢弃前 N 个。**最有价值的一节是用 402 trace 演示 30 秒定位**：Duration 30.7ms 异常地快 + 少两条 `SETEX`（拒付不落库）+ 红圈从 `bank.gateway_call` 逐层上传播，点开看到 `bank.decline_reason=card_expired` —— 全程没登服务器没 grep 日志。镜像 **22.3MB（Go 静态二进制）/ 167MB / 273MB**。新增 `apps/otel-demo/`（21 文件）、`scripts/otel-demo/`（压测+CDP 截图）、5 张实测截图与《OpenTelemetry微服务实战》；篇数 44→45 |
| 2026-12-11 | docs 全量整理：删 8 篇、修过时数字、重写索引 | **删除判据是「对象已消失」**，逐项核实过：`podman ps -a` 只剩 openldap / phpldapadmin → 删 Gerrit；`kubectl get ns mysql-ha` 为 NotFound 且 mysql 相关 PV 为 0 → 删 `07-mysql/` 三篇；ArgoCD 实测 AppProject 只剩 `default`、无 ApplicationSet、无 Rollout → 删四环境隔离篇；`生产架构与改造路线`（P0~P3 已完成）、`组件清单`（七套→实际 20+）、`验收测试用例`（podinfo 链路已断）内容已被根 README 覆盖。**保留并修数字的 11 篇**：`可观测性`（13 处：target 25→39、规则 32/7→12/69、看板 4→13、Pod 49→104、盘 82%→69%、CM 531KB→741KB）、`部署与回滚`（3 处）、`告警接入`（§2 旧规则总表 90 行整节替换为指向 `告警规则体系` 的说明 + 5 处数字）、`OpenTelemetry可观测性`、`Prometheus改造Thanos长期存储`、`流水线安全与构建监控`、`AI告警研判`（+ aiops inactive 提示）、`Grafana看板体系`（删 mysql-ha 待办行、修重复的 `## 1.` 标题、验收预期 down 2→0）、`访问层与证书`、`凭据与泄露审计`、`Rancher部署与汉化`、`Istio服务网格`。**四篇 GitLab CI 文档**（`CI-CD流水线`/`GitOps与ArgoCD`/`部署与回滚`/`CI-CD网络流量`）开头统一加运行态提示：GitLab 容器已不在，链路跑不起来，ArgoCD 侧仍 Synced/Healthy。索引重写：篇数 45→39、修 5 条死链、修审计表与「凭据占位约定」错位、维护约定的硬指标换成 18 域名 / 39 target / 12 组 69 条 / 13 看板 / 104 Pod |
