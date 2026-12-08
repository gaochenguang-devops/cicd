# 文档索引（docs/）

本目录按**看问题的角度**分七类共 30 篇，不按组件平铺。命名规则：`编号-主题` 只用于**目录名**，文件名用中文、以「是什么」而非「哪个组件」命名，**不再加 `08-` 这类序号前缀**；跨文档引用统一用 `docs/分类/文件名.md`。

> 全部内容来自现场实测（`kubectl` / `systemctl` / 各服务 API / 一次真实发版），不是设计稿。凡标注「不要再试」的，是已经踩过并确认做不通的路。

## 30 分钟上手顺序

1. `../README.md`「服务全景」+「凭据总表」—— 先知道有哪些系统、谁能登、口令是什么；
2. `01-入口与网络/CI-CD网络流量.md` —— 一次 push 到上线的 9 步链路，以及四层网络怎么走；
3. `02-流水线与交付/CI-CD流水线.md` —— GitLab CI 四个 stage 每一跳干什么；
4. `04-可观测与告警/可观测性.md` + `告警接入.md` —— 出问题去哪看、告警怎么进群；
5. 其余按需查。

---

## 01-入口与网络（怎么进来、流量怎么走）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [访问层与证书](01-入口与网络/访问层与证书.md) | MetalLB VIP `192.168.200.210` + 内部 CA 通配符证书 + nginx 边缘网关，14 个 `*.corp.local` 域名 | 新机器接不进来、证书报错、要加域名 |
| [CI-CD网络流量](01-入口与网络/CI-CD网络流量.md) | 主干 9 步链路 + Jenkins 独立链路 + 四层流量（名称解析/入口/应用 baseURL/镜像进出）+ 排障五步 | 问"一次提交到底走到哪了""为什么拉不到镜像" |
| [生产架构与改造路线](01-入口与网络/生产架构与改造路线.md) | 现状与生产态的差距、5 条组合原则、P0~P3 改造路线与执行记录 | 要往生产演进、做容量/高可用规划 |

## 02-流水线与交付（代码怎么变成线上 Pod）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [CI-CD流水线](02-流水线与交付/CI-CD流水线.md) | Harbor + GitLab Runner：构建 → 门禁 → 推镜像 → 写 deploy 分支 | 改 `.gitlab-ci.yml`、加新服务流水线 |
| [GitOps与ArgoCD](02-流水线与交付/GitOps与ArgoCD.md) | 清单与源码分家（`main` / `deploy`）、三道门禁、ArgoCD 自动同步与回滚 | 改同步策略、回滚、排查 Synced 不对 |
| [部署与回滚](02-流水线与交付/部署与回滚.md) | 从裸机到 GitLab×ArgoCD 跑通的第一阶段全记录 | 重建环境、补装组件 |
| [Jenkins部署](02-流水线与交付/Jenkins部署.md) | Jenkins 单节点部署、JCasC（目录模式 + reload 零重启）、PVC、OIDC 安全域、GitLab webhook 与 dev/test/main/tag 发布策略 | Jenkins 起不来、改 JCasC、push 不触发、tag 不出构建 |
| [Jenkins流水线](02-流水线与交付/Jenkins流水线.md) | Pipeline + Shared Library（maven-demo，构建 6 stage，含 Artifactory 与 Nexus 双制品发布 + 按环境部署 + prod 邮件审批） | 改共享库、加 Jenkins 任务、调审批 |
| [Sonar与Artifactory](02-流水线与交付/Sonar与Artifactory.md) | 代码扫描门禁与制品归档的部署、CI 接入、凭据口径；§11 制品库实际用途盘账、§12 界面中文化方案（用户脚本 `scripts/jfrog/artifactory-zh.user.js`） | 质量门禁不通过、制品找不到、想把界面变中文 |
| [OpenProject部署与集成](02-流水线与交付/OpenProject部署与集成.md) | 免费工单系统 OpenProject 15.5.1 社区版：PG+memcached+web/worker/cron 部署、LDAP 登录、Jenkins 回写工单、LDAP 组→项目角色同步（530/540 脚本 + 每小时 cron）；并固化 KC SSO/组同步/GitLab 原生集成属企业版的边界 | 要工单系统、要构建结果落到工单、要权限跟着 LDAP 走 |
| [JFrog制品库使用手册](02-流水线与交付/JFrog制品库使用手册.md) | 傻瓜式上手：登录、找/下/传、读 build-info、建仓库、权限天花板、命令行小抄、8 条故障对照、备份清理 | 第一次用 Artifactory、要取某个版本的包 |
| [Jenkins集成SonarQube](02-流水线与交付/Jenkins集成SonarQube.md) | 插件级接入：JCasC 声明 Sonar 服务 → `/sonarqube-webhook/` 回调 → `waitForQualityGate` 阻断；绿/红/回绿三段实测输出、门禁选择、8 条报错对照 | 改 Jenkins 扫描、门禁不生效、webhook 403 |
| [镜像与制品拉取](02-流水线与交付/镜像与制品拉取.md) | 镜像从 Harbor 进集群的两条路（域名 https / IP 名 containerd 别名） | 拉私有镜像失败、`no basic auth credentials` |
| [CI凭据治理](02-流水线与交付/CI凭据治理.md) | 方案 A 定义、GitLab 变量 / K8s Secret / Jenkins 凭据全量审计、4 项待收敛、轮换 SOP | 加流水线权限、口令轮换 |

## 03-身份与账号（一套账号登所有系统）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [统一身份SSO-Keycloak](03-身份与账号/统一身份SSO-Keycloak.md) | OpenLDAP → Keycloak（realm `corp`）→ 6 个系统 OIDC 对接，含 `redirect_uri` 与"用户已存在"两类故障的完整修法 | SSO 登录报错、加新系统接 SSO |
| [OpenLDAP目录](03-身份与账号/OpenLDAP目录.md) | `dc=corp,dc=local` 的目录结构、4 个组、overlay 与管理界面 | 改组织架构、查账号归属 |
| [LDAP新增用户手册](03-身份与账号/LDAP新增用户手册.md) | 加一个用户要动的 5 处（LDAP → Keycloak → GitLab → Jenkins 权限 → 业务系统角色） | 新人入职 |

## 04-可观测与告警（出问题怎么发现、通知给谁）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [可观测性](04-可观测与告警/可观测性.md) | Prometheus / ksm / node-exporter / Alertmanager / Grafana（4 张官方看板）/ blackbox，21 个 target | 加抓取目标、看板空、容量告警 |
| [告警接入](04-可观测与告警/告警接入.md) | 27 条规则 6 组、分组与抑制、钉钉加签接入 4 步、实测记录与 errcode 排障 | 加/调规则、告警没进群、要接新通道 |
| [企业微信告警接入教程](04-可观测与告警/企业微信告警接入教程.md) | 复用 `wechat-bridge`：建机器人 → 写 Secret → 重启桥 → 加 Alertmanager 路由 → 端到端验证，附排障与回滚 | 要把 critical 告警接进企业微信群 |
| [AI告警研判](04-可观测与告警/AI告警研判.md) | 本机 Ollama + 宿主 systemd 网关：Alertmanager 旁路研判、日志同步研判、模型选型坑与实测数据 | 要做告警降噪/日志归因、换模型、排查空返回 |
| [Prometheus改造Thanos长期存储](04-可观测与告警/Prometheus改造Thanos长期存储.md) | sidecar→MinIO→store→query→compactor 全链路改造：6 个坑的报错对照、隔离验证、容量与保留策略、回滚 5 分钟 | 要 30 天以上历史、全局查询、对象存储归档、换 S3 |

## 05-组件与测试（每个东西是干嘛的、怎么验）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [组件清单](05-组件与测试/组件清单.md) | 七套系统（GitLab / Keycloak / Jenkins / Harbor / SonarQube / Artifactory / ArgoCD）的职责与边界 | 交接、评审、判断"该不该上这套" |
| [Nexus制品仓库](05-组件与测试/Nexus制品仓库.md) | Maven 依赖源：单副本部署、LDAP 相对 DN 认证、Jenkins 共享库 `publishToNexus`、10 条踩坑对照（EULA 403 / 415 / 32 / Invalid mavenPath…） | 加 Maven 依赖源、CI 推制品、Nexus 报错 |
| [节点磁盘扩容与容器存储迁移](05-组件与测试/节点磁盘扩容与容器存储迁移.md) | 根分区 85% → 55% 的实测记录：新盘挂 `/var/lib/containerd`、在线预拷+停机切换、pause 镜像本地编译、Harbor 组件镜像被 GC 的循环依赖修法、71 个 Pod 重建 | 磁盘告警、DiskPressure、节点换盘 |
| [验收测试用例](05-组件与测试/验收测试用例.md) | GitLab × ArgoCD 交互测试用例与实测结论 | 回归、验收、演示 |
| [Gerrit实操练习手册](05-组件与测试/Gerrit实操练习手册.md) | `sandbox/lab` 沙箱：登录/SSH key → push 评审 → +2 合入 → 冲突 rebase 全流程，含排障与一键重置 | 想练 Gerrit、评审流程对不齐、冲突不会解 |

## 06-安全与发布（能不能公开、公开前要做什么）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [凭据与泄露审计](06-安全与发布/凭据与泄露审计.md) | 两轮扫描发现的 6 类明文残留与处置、仍然存在的内部信息暴露面、误提交后的清理与轮换优先级 | 上传 GitHub 前、怀疑泄露、轮换口令 |
| [ArgoCD四环境隔离与灰度落地](06-安全与发布/ArgoCD四环境隔离与灰度落地.md) | 四 AppProject + 双 ApplicationSet + RBAC + Rollouts 清单已在单节点跑通；审批的三层实现、越界 ns 被拒与 abort 自动回滚的实测记录、9 个踩坑 | 改 GitOps 清单、解释"审批怎么做"、复现灰度演练 |
| [发布冻结与基线操作手册](06-安全与发布/发布冻结与基线操作手册.md) | 傻瓜式：冻结/解冻/打基线/回到基线 4 条命令 + 4 个脚本；冻结挡回滚的实测证据、例外通道 4 步走、报错对照表、一页流程；第 9 节含 GitLab CE 侧 CI 闸口冻结（变量 + freeze-check）实测与"两侧同时冻"边界 | 大促冻结、值班回滚、交接给新人 |

## 07 数据库与高可用（MySQL 双节点怎么切、怎么验）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [MySQL双节点高可用方案设计](07-mysql/MySQL双节点高可用方案设计.md) | v0.3 设计稿：Keepalived 只管 VIP、HAProxy 只管转发、Go Agent 用 etcd 租约判定主从，`/health/rw`、`/health/ro` 端点契约与 RTO 预算 | 要按设计稿上生产、评审围栏与端点语义 |
| [K8s单机验证环境](07-mysql/K8s单机验证环境.md) | 在 192.168.200.12 单机 K8s 真跑起来的等价实现：目录、部署验收命令、3 场演练实测（切主 RTO 16s / 副本故障 4s 回落 / etcd 成员停摆），以及 8 个踩坑与 4 条已知限制 | 复现环境、排障、向生产迁移时看偏离点 |
| [ha-agent工程化改造](07-mysql/ha-agent工程化改造.md) | V1.1：660 行单文件拆成 8 个包；修 4 处正确性缺陷（围栏计时、快路径、FROZEN 让位、提升二次确认）；补频次门禁/指标/事件归档/slog/真实 healthz；vet+17 个单测进构建 Job；切主 RTO 16s→11s | 改 Agent 代码、评审可靠性、定位切换异常 |

---

## 维护约定

| 约定 | 说明 |
| --- | --- |
| 新增文档 | 先归到已有 6 类；确实开新类再用 `07-xxx`，不要建"其他/misc" |
| 命名 | 中文、说清"是什么"，不超过 12 个字；不要用版本号或日期做文件名 |
| 引用 | 一律写 `docs/分类/文件名.md`（正斜杠），不要写绝对路径 |
| 改完清单/脚本 | 同步改对应文档的"现状"行，文档里的数字（13 域名 / 21 target / 27 规则 6 组）是硬指标，别留旧值 |
| 凭据 | **一律不写明文**：文档写 `${VAR}`、清单写 `${VAR}`（envsubst）、脚本写 `__VAR__`（`python scripts/secrets/render.py` 渲染，Linux 兼容 `render.sh`）；真实值只放根目录 `.env`（不入库），新增变量同步补到 `.env.example` |
| 截图与日志 | 只贴可复现的命令与关键输出，不贴整屏截图 |

> 根目录 `README.md` 是总入口（服务全景、端口、凭据、常用命令）；本文件只负责"文档怎么找"。
---

## 审计记录

| 日期 | 做了什么 | 主要修正 |
| --- | --- | --- |
| 2026-11-27 | 全量事实比对（K8s 对象 / 域名 / 抓取目标 / 规则 / 凭据 / LDAP / 端口 / 容量） | 域名数 12→13、规则 6→18、目标 6→21、`8C/16G→8C/22G`、盘 45G/72%→52G/82%、Pod 46→49；SSO 与访问表的 Harbor 回调/地址改成 https；「external URL 未做」移入已完成；Jenkins 接 Sonar/Artifactory 的「未接」标记已关闭；补监控组件到部署清单；**同时发现 `30-prometheus.yaml` 与线上 CM 不一致（三个 job 被冲掉），已补回清单并恢复 21 target** |
| 2026-11-30 | 目录与命名整理 + 数字校准 | 06 目录两篇去掉 `08-`/`09-` 编号前缀（与"文件名用中文、不编号"约定对齐）：`08-argocd-multienv-gitops.md → ArgoCD四环境隔离与灰度落地.md`、`09-发布冻结与基线操作手册.md → 发布冻结与基线操作手册.md`，同步改索引与 H1；按线上 CM 实测把规则数从"20 条/5 组"校正为 **27 条/6 组**（新增 `corp-mysql-ha` 组 7 条），涉及本索引、`告警接入.md`、`可观测性.md`；新增《Jenkins集成SonarQube》并把《Jenkins流水线》2.2 节的"插件没装"更正为"已装 + 插件级接入" |
| 2026-12-01 | Jenkins 2.592 + 告警治理 + Kubernetes Cloud | 周版 2.592（jdk25）升级与弃用插件清理；JCasC 改 `oic` / `gitSource` / `entries+group`；新增 K8s Cloud，控制器 0 执行器，构建改跑 `maven` 标签 Pod agent（镜像 `library/jenkins-agent:jdk21-maven-kubectl`）；镜像构建从 Jib 改为仓库内 Dockerfile + Kaniko（`library/kaniko-executor:v1.23.2-shell`），构建 #39 SUCCESS 55s |
| 2026-12-01 | Jenkins 生产审批 + push 触发 + JCasC 目录化 | ⑦ 生产审批改共享库 `productionApproval`（HTML 邮件 + `${BUILD_URL}input/` + `submitter: platform-admins` + 240 min，结果邮件）；装 `gitlab-plugin` 打通 push 即构建（`tag_push_events` 需显式打开），dev/test 直发、main/tag 走审批（实测 #50/#51/#52/#55）；JCasC 由单文件 `jenkins-casc-full.yaml` 拆为 `manifests/jenkins/casc/` 目录模式 + `apply-casc.sh` reload 零重启（两次实证 `RESTARTS=0`） |
| 2026-12-01 | 新增《JFrog制品库使用手册》 | 傻瓜式全流程（登录/找/下/传/读 build-info/建仓库/权限天花板/命令小抄/故障表/备份清理）；补 Artifactory 用途盘账（92 个二进制 48.55 MB）与界面中文化方案（官方无中文包，交付 `scripts/jfrog/artifactory-zh.user.js`） |
| 2026-12-02 | Nexus Maven 仓库落地 + 节点磁盘扩容 | 新增 100G `/dev/sdb` 整盘挂 `/var/lib/containerd`，`/` 85%→55%、DiskPressure 消失；Nexus 部署并经网关 `nexus.corp.local` 暴露（16 个域名）；Jenkins 共享库新增 `publishToNexus`，业务流水线加第 ⑦ 阶段（原 ⑦⑧⑨ 顺延为 ⑧⑨⑩），`maven-demo-pipeline #61` SUCCESS 发布 `com/corp/maven-demo/1.0.61-1649d6bd59f0`；LDAP 权限改用「角色 id = LDAP 组名」映射（dev01 201 / qa01 403 实测），删除 3 条本地影子账号；新增《Nexus制品仓库》《节点磁盘扩容与容器存储迁移》 |

---

## 凭据占位约定

| 载体 | 写法 | 怎么变回真实值 |
| --- | --- | --- |
| 文档（本目录 / 根 README） | `${HARBOR_ADMIN_PASS}` | `set -a; source .env; set +a` 后用 `envsubst` 或直接读环境变量 |
| `manifests/*.yaml` | `${KEYCLOAK_ADMIN_PASS}` 等 | `envsubst < xx.yaml \| kubectl apply -f -`，或 `python scripts/secrets/render.py xx.yaml --out rendered/xx.yaml` |
| `scripts/**/*.sh` | `__KEYCLOAK_ADMIN_PASS__` 等 | `python scripts/secrets/render.py scripts/xx.sh --out rendered/xx.sh`（Windows/Linux 通用）；Linux 也可 `bash scripts/secrets/render.sh` |

新增/改口令的流程：改 `.env` → 改 `.env.example`（同名键）→ 改服务端 Secret → 文档里的变量名不用动（除非新增）。
漏了哪个变量：`python scripts/secrets/render.py --check --quiet` 会逐条报 `[missing]` 并以 3 退出；运行时会留下 `__XXX__` 字样，一眼可见。
| 2026-12-01 | 部署 OpenProject 社区版并完成集成 | 单节点新增 openproject 命名空间（PG16 + memcached + web/worker/cron，本地 PV 5Gi/4Gi）；网关加 openproject.corp.local；LDAP 认证源 corp-ldap（首次登录自动建号，实测 dev01 成功）；服务账号 svc-jenkins + API token 入 JCasC（openproject-token）；共享库新增 notifyOpenProject（curl 回写，规避未装 httpRequest、Host 校验 400、HTTPS 308 三坑），自检任务 op-notify-test3 回写 #37 成功；530-ldap-group-sync.py 补 LDAP 组同步；实测 EnterpriseToken 证明 OIDC/组同步/GitLab 集成为企业版 |
| 2026-12-01 | OpenProject 组→项目角色映射与定时同步 | 新增 540-map-groups-to-roles.py + ldap-group-roles.json（组作 principal，demo 项目 5 组入角色：platform-admins=项目管理员，devops/developers/qa=成员，test=阅读者）；sync-groups.sh 串联 530+540，550-install-cron.sh 装每小时任务，凭据落 /root/.op-sync.env(600)、日志 /var/log/openproject-sync.log；实测 dev01 无直接成员记录仍继承「成员」 |
| 2026-12-08 | Trivy 漏洞库改为离线导入 | 查明库停在 12-02 的真因：`dbRepository` 首位 `mirror.gcr.io` 不可达、ghcr.io blob 仅 84 KB/s，而扫描超时 5 分钟永远下不完；新增 `scripts/harbor/70-trivy-db-offline.sh`（16 线程 Range 下载 + sha256 校验 + 停扫描器换库），实测 151 MB 用 215 s；导入后 `UpdatedAt` 12-02→12-07，重扫 1.0.61 从 `Error`(94 s) 变 `Success`(6 s) |
| 2026-12-08 | 漏洞库托管到 Harbor | 新增 `scripts/harbor/71-push-db-artifact.py`，用 registry v2 API 把两个库推成 OCI artifact：`trivy/trivy-db:2`（151 MB，`...trivy.db.layer.v1.tar+gzip`）与 `trivy/trivy-java-db:1`（1013 MB，`...trivy.javadb.layer.v1.tar+gzip`，mediaType 不同，写错 trivy 找不到 layer）；values 改为 `insecure=true`、`skipUpdate=false`、两个源都指内网；实测主库 16 s 拉回 1.9 GB（外网 84 KB/s、内网 9.4 MB/s），Java 库 966 MiB 用 23 s，移走本地库后扫描仍 `Success` 11 s |

