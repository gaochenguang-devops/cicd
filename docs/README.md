---
title: 文档索引（docs 总入口）
service: docs
type: design
env: [all]
version: all
status: active
owner: Morning
updated: 2026-12-15
---

# 文档索引（docs/）

本目录共 **27 个文档单元 / 190 篇正文 / 80 个脚本**（26 个产品 + 1 个跨产品域 `70-关联与对接`），每个产品或域都带 `10-运维/`（日常运维手册）与 `11-脚本/`（安装与检查脚本），结构固定为 `docs/<域>/<产品>/<类型>/<文档>.md`，规范见 [`00-规范/文档归档架构规范.md`](00-规范/文档归档架构规范.md)。

**目录只答「这份文档属于哪个产品」**。要按环境、按文档类型找，用下面三张索引表；表由 `scripts/docs/71-docs-audit.ps1` 校验，与目录不一致会报 ERROR。

> 全部内容来自现场实测（`kubectl` / `systemctl` / 各服务 API / 一次真实发版），不是设计稿。凡标注「不要再试」的，是已经踩过并确认做不通的路。
>
> **2026-12-11 做过一次全量整理**：删掉 8 篇描述对象已消失的文档（清单与判据见文末「本轮整理」），修正保留文档里所有过期的规模数字，重写本索引。文档里的数字是**当天快照**，权威现状一律以根 [`README.md`](../README.md) §2 为准。

## 三种查法

### 索引一 · 按服务（26 个产品）

| 产品 | 域 | 文档 | 类型分布 | 脚本 | 入口 |
|---|---|---|---|---|---|
| backup | 10-平台基础 | 5 | guide1 · usage1 · design1 · interop1 · ops1 | 4 个 | [backup/README.md](10-平台基础/backup/README.md) |
| kubernetes | 10-平台基础 | 6 | guide1 · usage1 · runbook1 · config1 · interop1 · ops1 | 5 个 | [kubernetes/README.md](10-平台基础/kubernetes/README.md) |
| network | 10-平台基础 | 5 | guide1 · usage1 · design1 · interop1 · ops1 | 1 个 | [network/README.md](10-平台基础/network/README.md) |
| storage | 10-平台基础 | 6 | guide1 · usage1 · runbook2 · interop1 · ops1 | 3 个 | [storage/README.md](10-平台基础/storage/README.md) |
| gateway | 20-入口与安全 | 6 | guide1 · usage1 · runbook1 · design1 · interop1 · ops1 | 4 个 | [gateway/README.md](20-入口与安全/gateway/README.md) |
| keycloak | 20-入口与安全 | 5 | guide1 · usage1 · design1 · interop1 · ops1 | 3 个 | [keycloak/README.md](20-入口与安全/keycloak/README.md) |
| openldap | 20-入口与安全 | 6 | guide1 · usage1 · runbook1 · design1 · interop1 · ops1 | 3 个 | [openldap/README.md](20-入口与安全/openldap/README.md) |
| security | 20-入口与安全 | 6 | guide1 · usage1 · design2 · interop1 · ops1 | 3 个 | [security/README.md](20-入口与安全/security/README.md) |
| argocd | 30-交付流水线 | 9 | guide1 · install1 · usage1 · upgrade1 · rollback1 · config1 · design1 · interop1 · ops1 | 3 个 | [argocd/README.md](30-交付流水线/argocd/README.md) |
| artifactory | 30-交付流水线 | 5 | guide1 · usage1 · runbook1 · interop1 · ops1 | 2 个 | [artifactory/README.md](30-交付流水线/artifactory/README.md) |
| harbor | 30-交付流水线 | 5 | guide1 · usage1 · design1 · interop1 · ops1 | 4 个 | [harbor/README.md](30-交付流水线/harbor/README.md) |
| jenkins | 30-交付流水线 | 15 | guide1 · install1 · usage1 · upgrade1 · rollback1 · config2 · design6 · interop1 · ops1 | 5 个 | [jenkins/README.md](30-交付流水线/jenkins/README.md) |
| nexus | 30-交付流水线 | 6 | guide1 · install1 · usage1 · rollback1 · interop1 · ops1 | 2 个 | [nexus/README.md](30-交付流水线/nexus/README.md) |
| release | 30-交付流水线 | 7 | guide1 · usage1 · runbook2 · design1 · interop1 · ops1 | 1 个 | [release/README.md](30-交付流水线/release/README.md) |
| sonarqube | 30-交付流水线 | 6 | guide1 · install1 · usage1 · rollback1 · interop1 · ops1 | 3 个 | [sonarqube/README.md](30-交付流水线/sonarqube/README.md) |
| alertmanager | 40-可观测 | 8 | guide1 · install1 · usage1 · rollback1 · config2 · interop1 · ops1 | 3 个 | [alertmanager/README.md](40-可观测/alertmanager/README.md) |
| 可观测总览 | 40-可观测 | 7 | guide1 · usage1 · design3 · interop1 · ops1 | 2 个 | [design/README.md](40-可观测/design/README.md) |
| elk | 40-可观测 | 8 | guide1 · install1 · usage1 · upgrade1 · rollback1 · runbook1 · interop1 · ops1 | 3 个 | [elk/README.md](40-可观测/elk/README.md) |
| grafana | 40-可观测 | 5 | guide1 · usage1 · design1 · interop1 · ops1 | 3 个 | [grafana/README.md](40-可观测/grafana/README.md) |
| jaeger | 40-可观测 | 6 | guide1 · install1 · usage1 · rollback1 · interop1 · ops1 | 3 个 | [jaeger/README.md](40-可观测/jaeger/README.md) |
| otel | 40-可观测 | 7 | guide1 · usage1 · config1 · design2 · interop1 · ops1 | 3 个 | [otel/README.md](40-可观测/otel/README.md) |
| prometheus | 40-可观测 | 6 | guide1 · usage1 · runbook1 · config1 · interop1 · ops1 | 2 个 | [prometheus/README.md](40-可观测/prometheus/README.md) |
| thanos | 40-可观测 | 6 | guide1 · install1 · usage1 · rollback1 · interop1 · ops1 | 2 个 | [thanos/README.md](40-可观测/thanos/README.md) |
| openproject | 50-业务与组件 | 7 | guide1 · install1 · usage1 · upgrade1 · rollback1 · interop1 · ops1 | 3 个 | [openproject/README.md](50-业务与组件/openproject/README.md) |
| rancher | 50-业务与组件 | 8 | guide1 · install1 · usage1 · upgrade1 · rollback1 · runbook1 · interop1 · ops1 | 2 个 | [rancher/README.md](50-业务与组件/rancher/README.md) |
| istio | 60-服务网格 | 10 | guide1 · install1 · usage1 · rollback1 · runbook3 · config1 · interop1 · ops1 | 6 个 | [istio/README.md](60-服务网格/istio/README.md) |
| interop | 70-关联与对接 | 12 | guide1 · usage1 · runbook1 · config7 · design1 · ops1 | 2 个 | [interop/README.md](70-关联与对接/interop/README.md) |

### 索引二 · 按环境

这个集群是**基础设施单套 + 业务应用分环境**：Jenkins / Harbor / GitLab / ArgoCD / Keycloak / ELK / 监控 这些是全局一套，不存在 dev/test/prod 三份；分环境的只有业务应用，靠命名空间隔离。

| 环境 | 命名空间 | 承载 | 说明 |
|---|---|---|---|
| dev | `maven-gitops-dev`、`dev-app` | 业务应用（maven-demo 等） | 开发自测，可随时重建 |
| test | `maven-gitops-test`、`test-app` | 业务应用 | 提测环境 |
| prod | `prod-app` | 业务应用 | 生产，发布需审批 |
| 共用 | `jenkins` `harbor` `nexus` `sonar` `artifactory` `argocd` `keycloak` `openproject` `elk` `monitoring` `istio-system` `gateway` `longhorn-system` `rancher(cattle-system)` | 全部基础设施 | 单套，不做多环境复制 |

> 环境差异只写进各产品 README 的「环境矩阵」表，不要把一篇文档复制成四份。

### 索引三 · 按类型

| 类型 | 篇数 | 含义 | 覆盖的产品 |
|---|---|---|---|
| `guide` | 27 | 3 分钟看懂它是什么、边界在哪 | alertmanager、argocd、artifactory、backup、design、elk、gateway、grafana、harbor、interop、istio、jaeger、jenkins、keycloak、kubernetes、network、nexus、openldap、openproject、otel、prometheus、rancher、release、security、sonarqube、storage、thanos |
| `install` | 11 | 从零到能访问 | alertmanager、argocd、elk、istio、jaeger、jenkins、nexus、openproject、rancher、sonarqube、thanos |
| `usage` | 27 | 傻瓜式日常操作与排障 | alertmanager、argocd、artifactory、backup、design、elk、gateway、grafana、harbor、interop、istio、jaeger、jenkins、keycloak、kubernetes、network、nexus、openldap、openproject、otel、prometheus、rancher、release、security、sonarqube、storage、thanos |
| `upgrade` | 5 | 原来版本→目标版本 | argocd、elk、jenkins、openproject、rancher |
| `rollback` | 11 | 出事后往回走 | alertmanager、argocd、elk、istio、jaeger、jenkins、nexus、openproject、rancher、sonarqube、thanos |
| `runbook` | 14 | 专题排障与演练 | artifactory、elk、gateway、interop、istio、kubernetes、openldap、prometheus、rancher、release、storage |
| `config` | 16 | 这个开关是干什么的 | alertmanager、argocd、interop、istio、jenkins、kubernetes、otel、prometheus |
| `design` | 23 | 为什么这么设计 | argocd、backup、design、gateway、grafana、harbor、interop、jenkins、keycloak、network、openldap、otel、release、security |
| `interop` | 26 | 跨产品对接：上下游、对端配置、自检命令 | 26 个产品各 1 篇；跨产品域 `70-关联与对接` 下的 7 篇链路配置归入 `config`、1 篇总览归 `guide` |
| `ops` | 27 | 日常运维：巡检表、启停重载、容量水位、例行维护 | 27 个文档单元全部覆盖（26 个产品 + 跨产品域），每篇 `<产品>-运维手册.md` |

**2026-12-14 新增 `10-运维/`（`ops` 类型，27 篇）**：每篇固定 10 节骨架——运维边界（我负责 / 不归我管）→ 每天 5 分钟巡检（检查项 / 命令 / 期望值 / 异常动作四列）→ 健康判据 → 配置生效与重启 → 日志与指标位置 → 容量水位 → 例行维护节奏（日 / 周 / 月 / 季）→ 变更与回退入口 → 值班速查（症状 / 第一个命令 / 常见原因）。命令后一律给期望值，写的是 2026-12-14 实测数而不是「应该是」。**和 `runbook` 的分工**：`06-排障` 按症状组织（坏了怎么查），`10-运维` 按时间节奏组织（怎么让它别坏）。原 `10-脚本/` 因此顺延为 `11-脚本/`，全库 74 处引用已同步。

**2026-12-14 新增 `11-脚本/`（第十一个目录，不参与类型统计）**：26 个产品 + 跨产品域各有一个脚本目录，共 78 个可执行脚本 + 27 篇清单 README。分配原则是「安装类与检查类各取最小集」——安装类（install / deploy / prepare / migrate）回答「怎么把它搭起来」，检查类（check / verify / audit / diagnose / smoke）回答「它现在好不好」。脚本的权威副本在仓库 `scripts/<产品>/`，文档目录里是随包归档的快照，保证 `docs/` 能整体打包交付。单产品的交付物因此从「只有说明书」变成「说明书 + 可执行件」。入口在各产品 README 的「脚本」小节。

**2026-12-13 补齐了全部 11 篇 `rollback`**，每篇都写清了「可回退 / 不可回退」的分界：
`nexus`、`sonarqube`、`openproject`、`rancher`、`elk` 属于**只能恢复备份或前滚**（DB/索引格式单向），
`jenkins` 的坑在插件不随镜像降级，`thanos` 的风险集中在 compactor 单实例。
**2026-12-13 补了 4 篇 `upgrade`**，选的是"升级最容易翻车"的四个（`jenkins` 插件单向、`elk` 四件必须齐平、`openproject` 迁移不可逆、`rancher` 不支持降级），每篇都写清「退路是什么、什么条件下必须停手」。`upgrade` 现在覆盖 5 个产品，剩下一批组件的升级路径仍是空缺。

**2026-12-13 每个产品都补齐了「说明 + 使用」两篇**（`01-说明/<产品>-说明.md`、`03-使用/<产品>-使用手册.md`），共 52 篇，全部傻瓜式：
说明固定 8 节（一句话 / 解决什么·不解决什么 / 在本环境的架构 / 必须知道的概念 / 和谁有关系 / 从哪进去 / 出问题先看哪 / 该读哪篇），
使用固定 6 节（开始之前 / 第一次上手 / 日常任务 / 权限与角色 / 三条红线 / 我卡住了去哪查）。每条命令都写了「输什么 → 看到什么算成功」。

---

## 30 分钟上手顺序

1. 根 [`README.md`](../README.md)「服务全景」+「凭据总表」—— 先知道有哪些系统、谁能登、口令在哪；
2. [`40-可观测/design/08-设计/可观测性.md`](40-可观测/design/08-设计/可观测性.md) —— 48 个 target / 13 组 75 条规则 / 12 张看板的家底，以及**当前告警发不出去**的断点在哪；
3. [`30-交付流水线/jenkins/08-设计/Jenkins主导CI-CD方案.md`](30-交付流水线/jenkins/08-设计/Jenkins主导CI-CD方案.md) —— **现役主链路**：GitLab 拉码 → Jenkins 构建 → Harbor → Helm chart 仓 → ArgoCD 同步；
4. [`20-入口与安全/gateway/06-排障/流量走向与故障排查.md`](20-入口与安全/gateway/06-排障/流量走向与故障排查.md) —— **全域流量台账 + 六步分层排查法 + 10 个故障剧本**；配 [`访问层与证书.md`](20-入口与安全/gateway/08-设计/访问层与证书.md) 看 19 个域名怎么进来、证书谁签；
5. 具体某个组件怎么用：先进它的 `01-说明/` 看说明（3 分钟），再进 `03-使用/` 照着做（8 分钟跑完一次真实操作）；
6. 其余按需查。

> **一条重要前提**：老的 GitLab CI 链路（push → GitLab Runner → 写 `deploy` 分支 → ArgoCD）**当前跑不起来** —— GitLab 容器已不存在，宿主机 `podman ps -a` 只剩 `openldap` / `phpldapadmin`。相关的四篇（`CI-CD流水线` / `GitOps与ArgoCD` / `部署与回滚` / `CI-CD网络流量`）保留作设计与历史实测记录，开头都加了运行态提示。ArgoCD 侧仍在工作（`maven-helm-dev` / `maven-helm-test` 均 Synced/Healthy）。

> **2026-12-13 更正**：GitLab 19.6.1 已在 `192.168.200.12` 恢复运行（`https://gitlab.corp.local`，API 可用），GitLab Runner 以 shell 执行器在宿主机工作。新增的 **MR 门禁流水线**就跑在 GitLab CI 原生链路上，见 `30-交付流水线/jenkins/08-设计/合并请求门禁流水线.md`；上面那段「GitLab 容器已不存在」只反映当时状态，现已被这条新链路取代。

---

---

## 按主题串讲（旧分类，保留作导读）

以下七节是**同一条链路的串联讲解**，跨产品、按问题顺序组织，不是目录结构。找具体某个产品的文档，回到上面的「索引一」；找「所有回退方案」，看「索引三」。

## 主题导读 · 入口与网络（怎么进来、流量怎么走）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [流量走向与故障排查](20-入口与安全/gateway/06-排障/流量走向与故障排查.md) | **排障主入口**：五层模型（解析/VIP/入口/服务/后端）+ 6 类流量台账（南北向 19 站点、东西向 mesh、CI/CD 16 条边、镜像流、可观测三条管道、出网）+ 六步分层定位 + 20 条症状速查 + 10 个故障剧本 + 一页纸命令卡。**含 2026-12-13 实测的 4 个 P0 断点**（30090/30091/30881 三处死地址 + kaniko 镜像地址） | 出任何故障先翻这篇 |
| [访问层与证书](20-入口与安全/gateway/08-设计/访问层与证书.md) | MetalLB VIP `192.168.200.210` + 内部 CA 通配符证书 + nginx 边缘网关，19 个 `*.corp.local` 域名 | 新机器接不进来、证书报错、要加域名 |
| [CI-CD网络流量](10-平台基础/network/08-设计/CI-CD网络流量.md) | **历史版本**（2026-11-27）：主干 9 步 GitLab CI 链路 + Jenkins 独立链路。事实已过期（podinfo/webapp 已删、NodePort 已收敛），仅作设计留档 | 追溯历史设计 |

## 主题导读 · 交付流水线（代码怎么变成线上 Pod）

现役链路是 **Jenkins 主导**（前 5 篇）；`合并请求门禁流水线` 是反方向的配套（代码进 main 之前用 GitLab CI 挡住）；末尾几篇是老的 GitLab CI 链路，保留作历史记录。

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [Jenkins部署](30-交付流水线/jenkins/02-安装/Jenkins部署.md) | Jenkins 2.592 单节点部署、JCasC（目录模式 + reload 零重启）、PVC、OIDC 安全域、GitLab webhook 与 dev/test/main/tag 发布策略 | Jenkins 起不来、改 JCasC、push 不触发、tag 不出构建 |
| [Jenkins流水线](30-交付流水线/jenkins/08-设计/Jenkins流水线.md) | Pipeline + Shared Library（maven-demo，含 Artifactory 与 Nexus 双制品发布 + 按环境部署 + prod 邮件审批） | 改共享库、加 Jenkins 任务、调审批 |
| [Helm部署与八阶段流水线](30-交付流水线/jenkins/08-设计/Helm部署与八阶段流水线.md) | Helm 接管部署后的 8 阶段（参数校验/拉码/Nexus 打包/Sonar 门禁/发 jar/取 jar 打镜像/审批/helm 部署），含 adopt、agent 镜像塞 helm、回滚与 9 条报错对照 | 改 chart、发版、helm 报 forbidden/immutable |
| [Jenkins集成SonarQube](30-交付流水线/jenkins/07-配置/Jenkins集成SonarQube.md) | 插件级接入：JCasC 声明 Sonar 服务 → `/sonarqube-webhook/` 回调 → `waitForQualityGate` 阻断；绿/红/回绿三段实测、8 条报错对照 | 改扫描、门禁不生效、webhook 403 |
| [Jenkins主导CI-CD方案](30-交付流水线/jenkins/08-设计/Jenkins主导CI-CD方案.md) | **现役方案**：GitLab 拉码 → Jenkins 构建 → 按环境部署，与 GitLab CI 方案的取舍对比 | 想知道"现在到底怎么发版" |
| [ArgoCD Helm部署](30-交付流水线/argocd/02-安装/ArgoCD-Helm部署.md) | ArgoCD 直接读 `demo-maven` 的 chart 渲染部署：`valueFiles` + `parameters` 分层、selfHeal 实测 10 秒拉回副本、复制 harbor-regcred 的双重 base64 坑、AppProject `sourceRepos` 硬限制、`fullnameOverride` 导致 chart 不能复用 | 要让 ArgoCD 管 chart、报 repo not permitted、镜像拉不下来 |
| [ArgoCD 版本升级](30-交付流水线/argocd/04-升级/ArgoCD-3.6.6升级.md) | v3.5.9 → v3.6.6：`install.yaml` 会静默吃掉 `policy.csv`（786 字节 → 0）的坑与剥离方案、必须 `--server-side` 的原因；并用 HTTP 状态码（405/415/404）判定 ApplicationSet **UI 无删除按钮是前端未实现** | 想升级 ArgoCD、升级后 SSO 用户全废、想删 ApplicationSet 找不到按钮 |
| [流水线安全与构建监控](30-交付流水线/jenkins/08-设计/流水线安全与构建监控.md) | Harbor Trivy 漏洞扫描（含离线库托管到 Harbor）+ Jenkins 构建指标接入 Prometheus / Grafana | 扫描报 Error、构建指标不上图 |
| [Sonar与Artifactory](30-交付流水线/sonarqube/02-安装/Sonar与Artifactory.md) | 代码扫描门禁与制品归档的部署、CI 接入、凭据口径；§11 制品库实际用途盘账、§12 界面中文化方案 | 质量门禁不通过、制品找不到、想把界面变中文 |
| [JFrog制品库使用手册](30-交付流水线/artifactory/06-排障/JFrog制品库使用手册.md) | 傻瓜式上手：登录、找/下/传、读 build-info、建仓库、权限天花板、命令小抄、8 条故障对照、备份清理 | 第一次用 Artifactory、要取某个版本的包 |
| [镜像与制品拉取](30-交付流水线/harbor/08-设计/镜像与制品拉取.md) | 镜像从 Harbor 进集群的两条路（域名 https / IP 名 containerd 别名） | 拉私有镜像失败、`no basic auth credentials` |
| [CI凭据治理](30-交付流水线/jenkins/07-配置/CI凭据治理.md) | 方案 A 定义、GitLab 变量 / K8s Secret / Jenkins 凭据全量审计、4 项待收敛、轮换 SOP | 加流水线权限、口令轮换 |
| [OpenProject部署与集成](50-业务与组件/openproject/02-安装/OpenProject部署与集成.md) | 工单系统 OpenProject 15 社区版：PG+memcached+web/worker/cron、LDAP 登录、Jenkins 回写工单、LDAP 组→项目角色同步（每小时 cron）；并固化 KC SSO/组同步/GitLab 原生集成属企业版的边界 | 要工单系统、要构建结果落到工单、要权限跟着 LDAP 走 |
| [制品交付与端到端验收](30-交付流水线/release/08-设计/制品交付与端到端验收.md) | **十二阶段全链路实测（#77 / v1.0.9）**：只有 tag push 才触发 → Jenkins → Sonar/Trivy 双门禁 → Harbor → 生产审批 → Helm 部署 → 制品确认 → 组装 release 包 → GitLab Package Registry + Release；版本号 `tag+commit`（无构建号）、下载走 `https://gitlab.corp.local`；含包内目录解剖、四种部署方式入口、下载/验包命令、生产缺口清单、11 个坑的根因与修法 | 想知道"一次打 tag 到底产出了什么"、要复跑全链路、要拿制品包去现场装 |
| [合并请求门禁流水线](30-交付流水线/jenkins/08-设计/合并请求门禁流水线.md) | **改写进 main 之前的门**：开发提 MR 自动跑 `code-check → unit-test → sonar-scan → mr-summary`，MR 页面直接显示阶段、8 个用例、覆盖率 89.8% 和一条自动维护的汇总评论；`only_allow_merge_if_pipeline_succeeds` 使红着不能合（实测 `ci_must_pass`）；含 CE 没有 External Status Checks 的取舍、podman 跑 Maven + `--add-host` 指 Nexus/Sonar、整体指标门禁（New Code 首扫不判）、6 个坑 | 要加 MR 门禁、门禁不生效、MR 上只看到红叉看不到详情 |
| [CI-CD流水线](30-交付流水线/jenkins/08-设计/CI-CD流水线.md) | *（GitLab CI 历史路径；GitLab 仍在运行）* Harbor + GitLab Runner：构建 → 门禁 → 推镜像 → 写 deploy 分支 | 复跑老链路、理解 GitLab CI 写法 |
| [GitOps与ArgoCD](30-交付流水线/argocd/08-设计/GitOps与ArgoCD.md) | *（GitLab CI 历史路径；GitLab 仍在运行）* 清单与源码分家（`main` / `deploy`）、四道门禁、ArgoCD 自动同步与回滚 | 理解 GitOps 分支模型、回头看当时的设计 |
| [部署与回滚](30-交付流水线/release/06-排障/部署与回滚.md) | *（GitLab CI 历史路径；GitLab 仍在运行）* 从裸机到 GitLab×ArgoCD 跑通的第一阶段全记录 | 重建环境、补装组件 |

## 主题导读 · 身份与账号（一套账号登所有系统）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [统一身份SSO-Keycloak](20-入口与安全/keycloak/08-设计/统一身份SSO-Keycloak.md) | OpenLDAP → Keycloak（realm `corp`）→ 6 个系统 OIDC 对接，含 `redirect_uri` 与"用户已存在"两类故障的完整修法 | SSO 登录报错、加新系统接 SSO |
| [OpenLDAP目录](20-入口与安全/openldap/08-设计/OpenLDAP目录.md) | `dc=corp,dc=local` 的目录结构、5 个组（platform-admins / devops / developers / qa / users）、overlay 与管理界面 | 改组织架构、查账号归属 |
| [LDAP新增用户手册](20-入口与安全/openldap/06-排障/LDAP新增用户手册.md) | 加一个用户要动的 5 处（LDAP → Keycloak → GitLab → Jenkins 权限 → 业务系统角色） | 新人入职 |

## 主题导读 · 可观测（出问题怎么发现、通知给谁）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [可观测性](40-可观测/design/08-设计/可观测性.md) | Prometheus / ksm / node-exporter / Alertmanager / Grafana / blackbox 总览：**48 个 target（26 job）、13 组 75 条规则、12 张看板**；含"为什么不用 kube-prometheus-stack"与当前告警出口断点 | 加抓取目标、看板空、容量告警 |
| [可观测性现状评估与优化](40-可观测/design/08-设计/可观测性现状评估与优化.md) | **2026-12-13 全量体检 + 三阶段优化路线**（体检时 42 target，收敛后 41）：体检时 target 全 up 但只"用了一半"——41.6% 序列（65,474 条）花在 apiserver 直方图桶、同一份容器日志被 Filebeat 与 OTel 各读一遍、trace 双写 Tempo+Jaeger、Thanos 归档 3.2G 却没接进 Grafana（只能查 7 天）、Loki 无 ruler（日志告警 0 条）、告警只有钉钉一条通道；给出 13 项按投入产出排序的动作、5 段可直接用的 YAML、验收阈值（序列 157k→<130k）与"明确不做"的三件事 | 想优化监控成本、要 30 天以上历史、想加日志告警/SLO、判断监控是不是"表面在工作" |
| [一体化可观测平台](40-可观测/design/08-设计/一体化可观测平台.md) | **指标/日志/链路"一种信号一个栈"的总览**：采集统一（OTel 收 traces、Filebeat 收日志、Prometheus 抓指标）→ 存储分工（Thanos / ES / Jaeger）→ 查询分层（Grafana 2 个数据源、Kibana、Jaeger UI）→ 告警归一（74 条 + ES 3 条全进 AM）。含三条链路逐跳配置、trace_id 关联动线、容量保留矩阵、验收命令、7 项回滚与"明确不做"清单 | 改可观测架构、排跨组件故障、新人接手 |
| [告警规则体系](40-可观测/prometheus/07-配置/告警规则体系.md) | **13 组 75 条规则（71 告警 + 4 recording）**（另 3 条日志规则在 `es-alerts`；2026-12-14 删 `corp-heartbeat` 后曾降为 12 组 66 条，补 Thanos 4 条 + 12-15 的 `IstioCertRotateStalled` 后为 13 组 75 条）：三条设计原则、每组管什么、14 条阈值的物理依据、旧版 7 条失效规则怎么清、改规则的 6 步校验 | 加/调规则、规则不触发、告警没进群 |
| [告警接入](40-可观测/alertmanager/02-安装/告警接入.md) | 链路设计（规则 → AM 路由/分组/抑制 → bridge → 钉钉+邮件）、钉钉加签 4 步、9 类 errcode 排障 | 要接新通道、查钉钉 errcode |
| [TargetDown排查手册](40-可观测/prometheus/06-排障/TargetDown排查手册.md) | **`istio-mesh` 抓不到 15020 的完整排查法**：按 IP 反查 Pod → 看 Prometheus 的 `lastError` → 查谁选中了它；两类根因（图表 NP 只放业务端口 / Pod 被驱逐重建后首次长出 sidecar）；`podSelector: {}` 会误伤无策略组件；附全量审计脚本 `audit-sidecar-scrape.py` 与本轮 argocd 驱逐链路实测 | 又收到 TargetDown、宿主机 curl 200 但 Prometheus 抓不到、告警 IP 老在变 |
| [磁盘容量治理](10-平台基础/storage/06-排障/磁盘容量治理.md) | **`/` 90% → 67% 实录（释放 14G）**：podman 未用镜像 9.5G、Harbor Trivy 的 `.bak` 备份 3.3G、离线库传输副本 2.5G 各自怎么清；明确列出 Longhorn / Harbor blob / etcd 等**不能碰**的路径；三个增长源与每周维护 cron；kubelet 驱逐阈值实测点 | 盘满了、Pod 被驱逐、要清镜像、纠结哪些目录能删 |
| [Grafana看板体系](40-可观测/grafana/08-设计/Grafana看板体系.md) | **12 张看板**各自负责什么 + 首页全局筛选（数据源/集群/节点/命名空间四层变量）：节点变量为什么必须 join `node_uname_info`、Loki 为什么不能用 `.*`、741KB 的 CM 为什么不能用 `kubectl apply` | 加看板、筛选不生效、面板 No data |
| [AI告警研判](40-可观测/alertmanager/07-配置/AI告警研判.md) | 本机 Ollama + 宿主 systemd 网关：Alertmanager 旁路研判、日志同步研判、模型选型坑与实测数据。**网关当前 inactive** | 要做降噪/日志归因、重启网关、排查空返回 |
| [Prometheus改造Thanos长期存储](40-可观测/thanos/02-安装/Prometheus改造Thanos长期存储.md) | sidecar→MinIO→store→query→compactor 全链路改造：6 个坑的报错对照、隔离验证、容量与保留策略、回滚 5 分钟 | 要 30 天以上历史、全局查询、对象存储归档 |
| [OpenTelemetry可观测性](40-可观测/otel/08-设计/OpenTelemetry可观测性.md) | OTel Collector 0.160 DaemonSet + Loki 3.2.1 单体：指标与日志入库、7 个坑的报错对照、PromQL / LogQL 速查 | 想知道哪个 Pod 吃资源、要检索历史日志、给应用接 OTLP |
| [OpenTelemetry微服务实战](40-可观测/otel/08-设计/OpenTelemetry微服务实战.md) | **真实三语言微服务链路**：Go → Java(`-javaagent`) → Python → Redis，一条 trace 14 span / 3 服务 / 7 层；三种埋点范式对照、压测实测（QPS 44.4 / P50 135ms / 5xx=0）、用 402 拒付 trace 演示 30 秒定位故障、9 个真实坑 | 要给应用接埋点、看不懂 trace 瀑布图、面试讲 APM 落地 |
| [ELK日志平台K8s部署与使用](40-可观测/elk/02-安装/ELK日志平台K8s部署与使用.md) | **ES/Kibana/Logstash/Filebeat 8.15.3 全链路落地**：green 集群 39 主分片、80.7 万条日志 / 10 个日索引、五层验收判据、KQL 常用查询、ILM 7 天保留、与 Loki 的分工取舍；含镜像源不可达、Longhorn 阈值、ES 目录权限、元数据丢失、text/keyword 映射、`ignore_older` 踩软链等 **12 个坑**的报错对照；含 **6.7 经统一网关访问**（`https://kibana.corp.local` + Basic Auth，NodePort 30601 收回） | 要全文检索日志、按命名空间做聚合审计、部署 ELK 时报调度失败或查不到日志 |
| [ELK使用手册](40-可观测/elk/06-排障/ELK使用手册.md) | **傻瓜式操作手册（9 章）**：日志文件在哪、Filebeat/Logstash/ES/Kibana 每个配置项干什么、20 个真实查询场景、text 与 keyword 的实测差异、10 个常见任务配方（加采集/多行合并/grok/脱敏/改保留）、五步排障法与一页速查卡 | 第一次接手这套 ELK、要加一路采集、要改解析规则、查不到日志 |

## 主题导读 · 组件与测试（每个东西是干嘛的、怎么验）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [Nexus制品仓库](30-交付流水线/nexus/02-安装/Nexus制品仓库.md) | Maven 依赖源：单副本部署、LDAP 相对 DN 认证、共享库 `publishToNexus`、10 条踩坑对照（EULA 403 / 415 / Invalid mavenPath…） | 加 Maven 依赖源、CI 推制品、Nexus 报错 |
| [节点磁盘扩容与容器存储迁移](10-平台基础/storage/06-排障/节点磁盘扩容与容器存储迁移.md) | 根分区 85% → 55% 的实测：新盘挂 `/var/lib/containerd`、在线预拷+停机切换、pause 镜像本地编译、Harbor 组件镜像被 GC 的循环依赖修法 | 磁盘告警、DiskPressure、节点换盘 |
| [Rancher部署与汉化](50-业务与组件/rancher/02-安装/Rancher部署与汉化.md) | v2.13.3 装在本集群：Ingress host 不能是 IP → NodePort → `gateway` 反代成 `https://rancher.corp.local`；2.13 起 Dashboard 从 `releases.rancher.com` 动态加载，纯内网会白屏 → 331 个文件同源提供；汉化在 `userpreference.data.locale` 且 i18n 不读浏览器语言；subPath 挂载改了必须重建 Pod | 要装 Rancher、点开白屏转圈、界面改不了中文 |
| [Rancher使用手册](50-业务与组件/rancher/06-排障/Rancher使用手册.md) | 装好之后怎么用：15 章 + 17 张实测截图。语言坑（cookie `R_LOCALE`）、界面骨架、五分钟实战、三套入口别混（gateway / ingress-nginx / Istio）、权限两层模型、14 条故障对照 | 第一次用 Rancher、要教同事、排查 Pod 异常 |
| [Jaeger分布式追踪](40-可观测/jaeger/02-安装/Jaeger分布式追踪.md) | v2.23.0 单副本 + Badger + Longhorn 5Gi：v1 参数在 v2 全失效、`badger.ephemeral` 默认 true 会写 `/tmp`、uid 10001 与卷属主冲突、`Recreate` 策略、distroless 无 sh；空载 8m/70Mi，冷启动 22ms | 要装链路追踪、查慢接口、想打通 trace↔log |
| [HPA自动扩缩容](10-平台基础/kubernetes/07-配置/HPA自动扩缩容.md) | **HPA 不用装、装的是 metrics-server**：本集群 v0.7.2 + 四个关键参数、`autoscaling/v2` 逐字段与计算公式、两轮实测（演示 1→5→1；真实应用 1→3 遇 `exceeded quota` 卡住的完整排查）、9 条坑（request 太小、limit 封顶、GitOps 改回副本）与上线清单 | 要配自动扩缩、HPA 显示 unknown、扩了但 Pod 起不来 |

## 主题导读 · 安全与发布（能不能公开、公开前要做什么）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [全域安全防护方案](20-入口与安全/security/08-设计/全域安全防护方案.md) | **34 个组件的安全总账 + 加固手册**：三个攻击者视角实测「现在能打到什么」（ES 匿名可删索引、igw 直通业务、无防火墙 + SSH 允许 root 密码）、六层防护架构与可演示判据、逐组件现状→风险→动作→验证、P0 八项带命令、六维巡检脚本评分 **5/120**、四个应急剧本、面试讲法 | 做安全评审、要堵洞、准备安全岗面试 |
| [全栈备份与恢复方案](10-平台基础/backup/08-设计/全栈备份与恢复方案.md) | **15 个有状态组件的 RPO/RTO 总账 + 可跑脚本**：分层备份（每日 110M / 每周 2G / 镜像层硬链接增量 572K）、6 个恢复场景、3-2-1 落地与容量账、13 个实测坑、季度演练 | 备份从 0 到 1、盘要坏了、准备灾难恢复 |
| [凭据与泄露审计](20-入口与安全/security/08-设计/凭据与泄露审计.md) | 两轮扫描发现的 6 类明文残留与处置、仍然存在的内部信息暴露面、误提交后的清理与轮换优先级 | 上传 GitHub 前、怀疑泄露、轮换口令 |
| [发布冻结与基线操作手册](30-交付流水线/release/06-排障/发布冻结与基线操作手册.md) | 傻瓜式：冻结/解冻/打基线/回到基线 4 条命令 + 4 个脚本；冻结挡回滚的实测证据、例外通道 4 步走、报错对照表 | 大促冻结、值班回滚、交接给新人 |
| [环境体检与容量基线](10-平台基础/kubernetes/06-排障/环境体检与容量基线.md) | **一键只读体检**（`scripts/healthcheck/60-full-check.sh`）+ 2026-12-13 实测 OK12/WARN6/FAIL0：内存 82% 且 limits 超卖 172%、swap 已用 985Mi、无周期性备份、ES 无快照无副本、MinIO 92%、6 个 ns 缺 `harbor-regcred`（已修）、Longhorn 双卷 degraded（已修）、JobFailed 假告警（已修）；**纠正磁盘错觉**：containerd 在独立盘 sdb（47G）、备份在 sde（`/backup` 95G），根盘 68% 的真凶是 `/data` 23G（Harbor 14G + Thanos 3.5G） | 例行巡检、容量告警、怀疑"到处都不对"时先跑它 |

## 主题导读 · 服务网格（流量怎么管、加密怎么强制）

| 文档 | 一句话 | 什么时候看 |
| --- | --- | --- |
| [Istio服务网格](60-服务网格/istio/02-安装/Istio服务网格.md) | Istio 1.31.5 落地：版本为什么从 1.32.1 降下来（IST0142）、注入用删 Pod 不用 rollout restart、STRICT mTLS 三方对照、v1/v2 灰度 80/20→82/18 实测、故障注入/超时/重试的真实行为（重试不换桶）、15 条报错对照 | 装网格、接业务、做灰度、mTLS 打不开 |
| [Istio服务网格手册](60-服务网格/istio/06-排障/Istio服务网格手册.md) | **教学型完整手册**（2.6k 行）：原理层讲透控制面/数据面、iptables 劫持、15001/15006/15020、xDS 五类协议、SPIFFE 与 mTLS 握手、路由匹配顺序；安装层讲版本门禁与逐项解读；教程层按场景给完整 YAML + 实测结果，附 22 条报错对照与术语表 | 系统学网格原理、从零装一遍、按场景查配置、给团队培训 |
| [Kiali服务网格UI](60-服务网格/istio/06-排障/Kiali服务网格UI.md) | Istio 官配 Web UI（v2.36.0）落地：镜像转存 Harbor、`istio-system` 补 regcred、`internal_url`/`external_url` 新参数、网关 Basic Auth 代认证；**两个 `Loading...` 卡死坑**（地址栏带凭据 / 关掉 clustering）；拓扑图、配置校验、Envoy 下钻与三项验证实测（47 ns / 0.73 RPS / 100%） | 想用页面看网格、拓扑图空白、Kiali 一直转圈 |
| [注入范围治理](60-服务网格/istio/07-配置/注入范围治理.md) | **全域注入的复盘与收敛**：49 ns 全打了 injection、实际只有 14 个 Pod 带 sidecar（99 个是「重启才长出来」的定时炸弹）；7 类后果各有实证——6.4G 内存缺口、CronJob 永不结束（主容器 exit 0 但 sidecar 常驻）、NP 挡 15020、kube-system DNS、cert-manager webhook、longhorn iSCSI、网关双重代理；处置为 11 个业务 ns 保留 / 39 个关闭，附三条后续规范 | 要开注入、Job 一直不停、PodNotReady 不消失、纠结要不要全集群上网格 |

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
| 文档篇数 | 45 篇 / 八类 | **41 篇 / 七类** |
| 机器规格 | `8C/16G`、`8C/22G`、`8C/31.5G`、`8C 32.9GB` | **16 核 / 31 GiB** |
| 根盘 | 64G 用 52G（82%） | **64G 用 44G（69%）**，容器层已迁独立 100G 盘 |
| Prometheus target | 13 / 21 / 25 / 26 / 30（多处不一致） | **48 个 target / 26 个 job，全 up** |
| 告警规则 | 27 条 6 组 / 32 条 7 组 | **13 组 75 条** |
| Grafana 看板 | 4 张官方看板；CM 531KB | **12 张；数据源 2 个（thanos-main / es-main）** |
| Pod 数 | 49 个 | **113 个**（运行中实测） |
| 入口域名 | 14 个（部分写 13 / 15 / 16） | **21 个已登记 DNS**：19 个走 gateway（`.210`，443+80，200/302/401/403）+ 2 个 `maven-demo-*` 走 istio（`.200`，仅 80） |
| 黑盒探测 | 13 / 14 混用 | **12 条** |

`82% / 18%`（Istio 灰度权重）不是过期数字，是那次实测的流量比例，保留。

### 曾经悬着、现已结案的五件事

1. ~~**告警出口断了**~~ **已修（2026-12-12）**：`route.receiver` 原指向 `192.168.200.12:8095`（无监听），已切到 `dingtalk-ops` → `dingtalk-bridge`，钉钉与邮件双通道实测可达。
2. ~~**两个 502 域名**~~ **已清理（2026-12-12）**：`podinfo.corp.local` / `webapp.corp.local` 的网关路由、证书 SAN、探测目标全部移除。
3. ~~**网关配置漂移**~~ **已回灌（2026-12-13）**：以集群为准重生成 `manifests/gateway/20-nginx-config.yaml`（374 行 / 22 个 `server_name` / 17,608 字节），`kubectl diff` **输出为空**即仓库与集群一致。漂移机制仍在（手改 CM 不回写就会再漂），每次改入口前先跑 `kubectl diff`，见 [`流量走向与故障排查.md`](20-入口与安全/gateway/06-排障/流量走向与故障排查.md) §8。
4. ~~**CI 死地址**~~ **已修（2026-12-13）**：唯一真实断点是 JCasC Pod 模板的 `kaniko.image=192.168.200.12:30090`（NodePort 已删），已改为 `harbor.corp.local/library/kaniko-executor:v1.23.2-shell` 并热重载；Jenkinsfile 与共享库在 GitLab `main` 上早已使用域名/集群内地址（本地旧副本已同步）。#89 实测镜像推送成功（`sha256:f8533017…`），详见 [`流量走向与故障排查.md`](20-入口与安全/gateway/06-排障/流量走向与故障排查.md) §4.3。
5. ~~**DNS 三处缺口**~~ **已补齐（2026-12-13）**：宿主 `/etc/hosts`、CoreDNS `coredns-corp-hosts`、Windows hosts 统一为 **21 条**（19 个 gateway 站点 → `192.168.200.210`，`maven-demo-dev/prod` → `192.168.200.200` 仅 80），并清掉残留的 `podinfo` / `webapp`。三处 × 21 域名实测全部命中，详见 [`流量走向与故障排查.md`](20-入口与安全/gateway/06-排障/流量走向与故障排查.md) §4.4。

---

## 维护约定

| 约定 | 说明 |
| --- | --- |
| 新增文档 | 先归到已有 7 类；确实开新类再用新编号，不要建"其他 / misc" |
| 命名 | 中文、说清"是什么"，不超过 12 个字；不要用版本号或日期做文件名 |
| 引用 | 一律写 `docs/分类/文件名.md`（正斜杠），不要写绝对路径 |
| 数字 | 改完清单/脚本，同步改对应文档的"现状"行。**当前硬指标：21 域名（19 gateway + 2 istio）/ 48 target / 13 组 75 条 / 12 张看板 / 16 核 36 GiB**，别留旧值 |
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
| 2026-12-11 | **纠正误判**：GitLab 从未下线；docs 篇数 39→40 | 上一行写的"GitLab 容器已不在、链路跑不起来"**是错的**，当天复核：`gitlab-ctl status` 八个组件（gitaly/workhorse/nginx/postgresql/puma/redis/sidekiq/logrotate）全部 `run`，`gitlab-runner` 服务 `active`（v19.6.1），`GET /api/v4/runners/all` 返回 runner `podinfo-shell-podman` `online=true`。误判来源是只看了 `podman ps -a`（容器化组件）而漏掉 RPM 安装的主体。四篇文档开头提示已全部改写为准确表述 |
| 2026-12-11 | 打通"tag → 12 阶段 → 制品包上传 GitLab"全链路 | **流水线从 8 阶段扩到 12 阶段**：新增 ⑥b 镜像漏洞门禁（轮询 Harbor Trivy `scan_overview`，等 `Success` 再按 severity 判，`Critical=0 High=9 Medium=6 Low=9` 放行）、⑨ 制品确认（`input` + 30 分钟超时按 `BUILD_RELEASE` 兜底）、⑩ 组装 release 包（jar + chart + docs + scripts + deploy → `VERSION`/`manifest.txt`/`md5sum.txt`）、⑪ 上传 Generic Package Registry 并建 Release。**#73 全绿**：制品 `maven-demo-1.0.73-73e98b6a77cd.tar.gz` 36966 字节 / 32 文件 / md5 `ea1bfd48…`，下载回读 sha256 一致，包内 `md5sum -c` 31 条全 OK；镜像 digest `0800bb1b…`；Helm `revision=7`、`/healthz`=200、业务 `total=71.09`。**七个真坑**：①`String.eachLine` 在 CPS 下 method-mismatch（改 `split` 索引循环）；②Groovy `"""` 吃掉反斜杠导致 grep pattern 错位、门禁"假绿"（改 `tr -d '\042'` 拆 JSON）；③`gitlab-pat` 是 usernamePassword 不能当 string；④`\${name}` 触发 `set -u` 退出码 2；⑤Jenkins 全局库缓存 + GitLab 提交可见性延迟导致"落后一版"（提交后等 60~90 秒再打 tag）；⑥`kubectl create cm --from-file` 误删另两个 key（从运行中 Pod 的 `casc/..data/` 抢救）；⑦Release 422 `tag does not exist`（制品 tag 是流水线自造的，先 `GET /tags` 探测再补建）。新增 `vars/checkImageScan`、`vars/buildReleasePackage`、`vars/publishReleaseToGitLab` 与《制品交付与端到端验收》；篇数 39→40 |
| 2026-12-11 | 三条改造落地并跑通 **#77（v1.0.9）**：只有 tag 触发 / 版本号去构建号 / 下载域名化 / 确认提示醒目 | **①只允许 tag push 触发**：GitLab webhook（`hooks/3`）改 `push_events=false`、`tag_push_events=true`、`merge_requests_events=false`；job SCM `branchSpec` 只留 `refs/tags/*`（删 `*/main`）；`<triggers>` 里本就无 cron（`<spec></spec>` 为空），无定时构建。**②版本号 `tag+commit`**：`1.0.9-c18fa270bb5e`，彻底去掉 `BUILD_NUMBER`（手动构建退化 `snapshot-<sha8>`），镜像/包名/`VERSION`/Helm tag/Release 名五处同串，重跑同 tag 幂等。**③下载地址域名化**：`https://gitlab.corp.local/api/v4/projects/4/packages/generic/...`，共享库四处 curl 统一带 `-k`（证书 `CN=gateway.corp.local`，SAN 无该域名，不带 `-k` 直接 HTTP 000）。**④⑨ 确认醒目化**：阶段名带 `⏸`、`currentBuild.description` 四态流转（`⏸ 等待制品确认` → `📦 正在生成` / `⏭ 已跳过` → `✅ 制品已上传｜<包名>（<md5>）`）、`emailext` 主题 `【待确认·制品包】`、控制台框线大字 + `ok: '✅ 确认：生成并上传制品包'`。**#77 实测**：129.9 s，`Tests run: 8`，`Critical=0 High=9`，`revision=9`，`health=200`，制品 `maven-demo-1.0.9-c18fa270bb5e.tar.gz` **36977 字节 / 32 文件 / md5 `e5d3e0b4…` / sha256 `aae11922…`**，域名下载 `http=200`、`md5sum -c` 31 条全 OK，Release 挂真 tag `v1.0.9`。**三个新坑**：⑧自触发循环（⑪ 造 tag 建 Release → 被 `tag_push_events` 再拉起，改「用触发 tag 原名 + 空则跳过 + ① 拦截 `^v?\d+(\.\d+)+-[0-9a-f]{7,40}$`」三层）；⑨**lightweight checkout 在 `refs/tags/*` 下 NPE**（`findRef` 拿到通配符 → null，`GitSCMFileSystem:118`），改 `lightweight=false`；⑩改 job 配置只有 script console 可行（python urllib 500 / curl 无 crumb 403 / 带 crumb 仍 500 / console `setLightweight(false)` 200），另记 `GitSCM` 无 `setBranches()`、`branchFilterName` 不持久化。新增 `scripts/jenkins/410~419` 诊断脚本；篇数不变，`制品交付与端到端验收` 按 #77 全量重写（8 坑 → 11 坑） |
| 2026-12-13 | 给 Istio 装上 Kiali（官方 Web UI）并接进门 | Kiali 2.36.0 / 镜像 `harbor.corp.local/apps/kiali:v2.36.0`（podman 从 quay.io 转存）/ `istio-system` 单副本；`istio-system` 原本缺 `harbor-regcred` 需从 `test-app` 复制；2.36 起 `in_cluster_url`/`url` 废弃改 `internal_url`/`external_url`；认证 `anonymous` + 网关 Basic Auth（`monitoring`），网关加 `kiali.corp.local`（backend ClusterIP `10.100.193.35:20001`）、`expected-status.tsv` 加 `kiali 401` 基线（19 站点）、CoreDNS `corp.hosts` 补域名。**两个 `Loading...` 卡死坑**：①地址栏带 `user:pass@` → 浏览器把凭据带进 `location`，前端 `fetch()` 抛 `Request cannot be constructed from a URL that includes credentials`；②`kiali_feature_flags.clustering.enabled=false` 会让前端读不到 `status.clusters`。实测：`/api/status` 200（K8s 1.32.13 / Prom 2.55.1 / Jaeger 2.23.0）、47 命名空间、`test-app` 图 2 节点 1 边 / 0.73 RPS / 100% 成功率、`maven-demo` 延迟 47.51ms；token 模式下 Bearer 直连 API 一律 401（只认 cookie）。新增 `manifests/istio/kiali-values.yaml`、`scripts/istio/01~04,09`、《Kiali服务网格UI》；篇数 45→46 |
| 2026-12-13 | 可观测性全量体检（新增 1 篇，篇数 52→53） | 体检范围：Prometheus 22 job / 42 target / 157,351 序列 / 5,150 样本每秒 / TSDB 1.7G、Alertmanager 8 条抑制且只有钉钉一条通道、69 条规则 12 组、Grafana 3 数据源 13 看板、Loki 72h 且**无 ruler 段**、Tempo `block_retention` **24h** 与 Jaeger 双写、ELK 8.15.3 ILM **delete 365d**、OTel Collector **110m CPU**（全命名空间第一）、Thanos compactor raw 30d / 5m 90d / 1h 永久、MinIO 3.2G。**四条硬结论**：①Grafana 没有 Thanos 数据源，30/90 天归档在 UI 上查不到；②apiserver 系直方图桶占 65,474 条序列 = 41.6%；③同一份 `/var/log/pods` 被 Filebeat 与 OTel filelog 各采一遍；④trace 同时写 Tempo + Jaeger，两边保留都只有 1 天。路线：阶段一 A~E（约 2 小时，Grafana 接 Thanos / 裁直方图桶 / Loki ruler 三条日志告警 / 第二通道 / Watchdog 心跳）、阶段二 F~I（日志分工、trace 单栈、控制面指标、入口 RED）、阶段三 J~M（SLO、事件采集、TSDB 备份、看板补齐），验收阈值序列 157k→<130k |
| 2026-12-13 | **阶段一 A~E 全部落地（Grafana 接 Thanos / 裁桶 / Loki 日志告警 / 双通道 / Watchdog）** | 按体检报告执行并逐项实测：**A** `grafana-datasource` 加 `thanos.yaml`（uid `thanos-main` → `thanos-query:10902`），数据源 3→4；**B** `kube-apiserver` job 加三条 `metric_relabel_configs` 丢 16 个 `le`，桶 24→**8**，`apiserver_request_duration_seconds_bucket` 18,408→6,136、`etcd_request_duration_seconds_bucket` 18,744→6,248，live 序列 157,351→**121,033（-23%）**（`prometheus_tsdb_head_series` 仍 158k 是因为 stale series 要等 2h head 截断）；**C** `loki-config` 加 `ruler`（本地目录 `/etc/loki/rules`、`alertmanager_url` 指 AM）+ 新 CM `loki-rules`（key 不能带斜杠，用 items 映射 `fake/corp-logs.yml`），3 条规则 `ContainerOOMKilled`/`AppPanicBurst`/`UpstreamConnRefused`，`/loki/api/v1/rules` 可见；**D** 路由 `Watchdog`、`critical` 均 `dingtalk-ops(continue)+wechat-ops`，`wechat-webhook` Secret 不存在时 bridge 打日志返回 200（不产生失败计数但不真送），真送达仍是 `dingtalk-bridge` 的钉钉+QQ 邮件双发；**E** 新增第 13 组 `corp-heartbeat`（`Watchdog: vector(1)`），规则 **13 组 70 条**、42 target 全 up、通知失败率 0。顺手修掉仓库 `40-alertmanager.yaml` 里过期的 `receiver: aiops`。新增 `scripts/observability/50~52`、清单 5 个文件同步，文档加 §9 执行记录 |
| 2026-12-13 | **阶段二：按"一种信号一个栈"重构 → 指标/日志/链路一体化** | 用户拍板：日志只走 ELK、Prometheus 只抓取+算规则、Thanos 做唯一指标源、OTel/Jaeger 只做链路。落地：**①** 删 `prom-main`/`loki.yaml`/`tempo.yaml`，Grafana 只剩 `thanos-main`(默认)+`es-main`——实测 thanos-query 走 sidecar remote-read 能读到 head，`count(up)` 两个源同刻都是 42、近 15 分钟 query_range 15 个点齐全，所以"实时也得留 Prometheus 源"是伪需求。**②** OTel Collector 由 4 类信号砍到只 traces（删 filelog/hostmetrics/kubeletstats/loki/prometheus 出口），CPU 110m→**1m**、内存 159→**49Mi**；自监控改 `service.telemetry.metrics.readers` 绑 `0.0.0.0:8889`（默认 127.0.0.1:8888 在 hostNetwork 下抓不到，且探针打 8889 会反复重启）。**③** Loki/Tempo 副本置 0、Service 删除（PVC/CM 保留），释放 **747Mi**；Prometheus 删 loki/tempo job、retention 7d→**3d**（长期在 Thanos），规则 70→**68 条**（删 LokiDown/TempoDown），target 42→**40 全 up**。**④** Kibana basic 版无告警，新增 `es-alerts`（60 行 Python，14Mi）轮询 ES `_count` 推 AM：实测打 15 行 `connection refused` → `push UpstreamConnRefused firing=True value=11` → AM 出现该告警走钉钉。**⑤** ES ILM delete 365d→**90d**；删 `otel-infrastructure` 看板（依赖已停采的 hostmetrics），首页日志面板 Loki→ES，看板 13→**12**。**⑥** 链路验证：`61-otel-smoke-test.py` 发 OTLP/HTTP span → `accepted_spans=1`/`sent_spans{otlp/jaeger}=1` → Jaeger `/api/v3/traces/<id>` 200。**三个坑**：`kubectl apply` 是合并语义删不掉 CM 里的 key（改 `replace`）、`grafana-dashboards` 撞 256KB annotation 上限（同上）、Jaeger v2 删了 v1 API 所以 Grafana 不能挂 Jaeger 数据源。新增《一体化可观测平台》1 篇 + `scripts/observability/60~62` |
| 2026-12-13 | **阶段二补丁：spanmetrics + 首页日志面板** | 阶段二把 Tempo 关掉后，4 个面板（app-red 3 个 + otel-service-map 1 个 + 首页 1 个）查的 `traces_spanmetrics_*` 彻底没数据；首页日志面板只换了数据源、查询仍是 LogQL，也是空的。**①** OTel Collector 加官方 `spanmetrics` connector（trace→指标），导出本机 `:8890`，Prometheus 加 `otel-spanmetrics` job（41 target 全 up）；实测新指标名为 `traces_calls_total` / `traces_duration_milliseconds_bucket`、维度标签 `service_name`，与 Tempo 那套完全不同，6 处表达式已按真实名改完。**②** 实测 Grafana 11.3 的 ES 插件：纯 date_histogram ✅、纯 terms ✅、两级桶组合 frames=0 ❌；于是把首页一个空面板拆成「日志行速率（全集群）」+「日志量 Top 命名空间」，集群内打 `/api/ds/query` 验证 frames=1 / sum≈14.8 万。**③** 大 CM（看板 460KB）必须 `apply --server-side`；CM 卷热更新有 30~90s 延迟，否则 promtool 校验的是旧文件。文档：新增《一体化可观测平台》§5.4 + 评估报告 §10.9 |
| 2026-12-13 | **阶段三：看板数据空修复（780 条表达式 758 有数）** | 12 张看板全量体检，空/报错 655+1 → **22+0**。五个真根因：**①** 面板数据源硬编码 `prom-main`（阶段二已删）→ 12 张全迁 `thanos-main`，4 个变量 `current` 同步，`logs_ds` 保持 `es-main`；**②** KSM 2.14 把 `kube_hpa_*` 改名 `kube_horizontalpodautoscaler_*`、`*_labels` 改 `*_created` → 全量改名；**③** KSM `--resources` 白名单缺 endpoints/ingresses/secrets/networkpolicies，官方看板 7 个「资源数量」查询永远 0 → 白名单补齐（实测 `kube_endpoint_info`/`kube_ingress_info`/`kube_secret_info` 全部出现）；**④** Collector 加官方 `servicegraph` connector（`_request_total{failed="true"}` 形态，无独立 `_failed_total`），服务拓扑 5 处复活；**⑤** node-exporter 打开 `processes/tcpstat/systemd/interrupts`（systemd 必须挂 `/run/systemd` + `/run/dbus`，否则 `couldn't get dbus connection`）。另外 22 个 VM 不可能有数据的面板（PSI/hwmon/EDAC/电源/变频/限频）从 1860 删除。验收：Grafana API 侧 12 张看板、`prom-main` 残留 0、面板 283；`/api/ds/query` 实测 CPU 13.02%、probe_success=1、Pod 113。文档：《一体化可观测平台》新增 §10.1，脚本 `scripts/observability/85~90` |
| 2026-12-13 | **新增《流量走向与故障排查》；修正 kaniko 镜像地址并跑通 #89** | 全域取证（三层入口 TCP / 11 站点 HTTP / 集群内 14 条 URL / JNLP 隧道 / 三个旧 NodePort）：`192.168.200.{210,200,201}` 全部连通，11 站点 200/302/401 均正常，集群内 gitlab·sonar·sonarqube.sonar.svc·jenkins-metrics·ES·kibana·thanos-query·jaeger 全通，Prometheus `count(up)=41` / `sum(up==0)=0`。**真断点只有一个**：JCasC `10-core.yaml` 的 `kaniko.image=192.168.200.12:30090/...`（NodePort 已删）→ 已改 `harbor.corp.local/library/kaniko-executor:v1.23.2-shell`，CM `replace` + JCasC 热重载，template id `2faa4e89`→`6b08f153`、**Pod 未重启**；Pod 内 CM 挂载 32s 刷新（K8s 卷同步延迟，别立刻 reload）。**一处误判已纠正**：仓库里的本地 `pipeline/jenkins/demo-maven/Jenkinsfile` 是过期副本（8 阶段、写死 30090/30091/30881），GitLab `main` 的 12 阶段版与共享库默认值**早已改好**，本地已同步（12,709B → 24,770B），`docs` 与回复中的"三处死地址"结论据此更正。**#89 验证**（tag v1.2.7 / commit 162efd2b）：`Tests run: 8` 零失败；Sonar `projectStatus=OK`；kaniko 实际镜像 `harbor.corp.local/library/kaniko-executor:v1.23.2-shell`；`Pushed harbor.corp.local/apps/maven-demo@sha256:f8533017...`（tag `1.2.7-162efd2bf74b`）；Trivy `Critical=0 High=9 Medium=6 Low=9`；40 秒到 ⑦ 生产审批挂起（未代替人点审批）。另记 P1：`manifests/gateway/20-nginx-config.yaml` 18 段 vs 集群 CM 22 段，直接 apply 会删 4 站点；宿主 `/etc/hosts` 与 CoreDNS `coredns-corp-hosts` 均缺 `jaeger/longhorn/kiali/maven-demo-*` 且残留已删的 `podinfo/webapp`。文档含五层模型、6 类流量台账（CI/CD 拆成 16 条边）、六步分层定位、20 条症状速查、10 个故障剧本、一页纸命令卡；旧 `CI-CD网络流量.md` 标注为历史留档 |
| 2026-12-13 | **补齐两处遗留：gateway 回灌 + DNS 三处对齐** | **① gateway 配置漂移**：以集群 CM `gateway-nginx-conf` 为源重生成 `manifests/gateway/20-nginx-config.yaml`（374 行 / 22 个 `server_name` / 17,608 字节，原 18 段），`kubectl diff -f` **输出为空** = 幂等，现在 apply 仓库文件不会再删站点；漂移机制仍在，改入口前先 diff。**② DNS**：三处统一为 21 条——宿主 `/etc/hosts`（原 16 条 + 1 行重复，缺 jaeger/longhorn/kiali/maven-demo-*）、CoreDNS `coredns-corp-hosts`（原 16 条，缺 longhorn/jaeger/rancher/openproject/nexus，残留 podinfo/webapp）、Windows hosts（原 21 条但含 podinfo/webapp，缺 maven-demo-*）。分流规则：19 个 gateway 站点 → `192.168.200.210`（443+80），`maven-demo-dev/prod` → `192.168.200.200`（**仅 80，无 443**）。实测：宿主 `getent` 全命中；CoreDNS `replace` 后 **20 秒** Pod 内生效（hosts 插件按 mtime 自动重载，无需重启 CoreDNS）；Windows `curl https://podinfo.corp.local` → `000`（残留确已清除）；服务器侧 19 站点 `200/302/401/403` 全符合预期、`http://maven-demo-prod.corp.local` → 200。文档：`流量走向与故障排查.md` 新增 §4.4「DNS 三处一致性」+ 更新 §4.2 表格与 §8 漂移警告；README 悬案全部结案 |
| 2026-12-13 | **全域环境体检：修 4 类隐患，发现 3 个结构性问题** | 新增 `scripts/healthcheck/60-full-check.sh`（只读，8 组检查，退出码 1=有 FAIL），实跑 **OK12 / WARN6 / FAIL0**。**已修**：① 6 个 ns 缺 `harbor-regcred`（`maven-gitops-dev/test`、`hpa-demo`、`monitoring`、`openproject`、`otel-demo`）——Pod 当时 Running 只因镜像本地已有，重新调度必 `ImagePullBackOff`；② Longhorn 两卷 `numberOfReplicas=3` 在单节点永远 degraded → 改 1，实测 `healthy`；③ `JobFailed` 用 `kube_job_status_failed > 0` 对已完成 Job 永久触发（5 条里 4 条是 Helm hook/DB init 这类），改 `unless on(namespace,job_name) kube_job_status_succeeded > 0`，`promtool` 68 条通过、热加载后 0 alerts；④ 规则仓库/集群不一致 → `kubectl replace` 回灌，`kubectl diff` 0 行。**结构性问题（待决策）**：内存 82%/36G、limits 超卖 172%、swap 985Mi，12-12 03:47 有 fleet/gitjob/helmops/filebeat/logstash/kibana 同时 `exitCode 255`（无内核 OOM 记录 = 容器级 cgroup OOM）；`130-backup.sh` 存在但 **crontab 里没有**，且同一份备份在 `/backup`、`/home/backup`（md5 完全相同，1397 文件）各存一份；ES 单节点无副本无快照仓库（`{}`）、MinIO 471/512Mi 是唯一活跃告警。**纠正两个磁盘误判**：containerd 在独立盘 sdb（47G/100G，镜像 content 11G），备份已在 sde 的 `/backup`（16G/95G），根盘 43G 里 `/data` 占 23G（harbor 14G + thanos 3.5G + prometheus 1.6G）——之前把 `du /` 的跨挂载统计当成根盘占用是错的。另记：4 个空壳 ns、podman 里仍在跑 openldap/phpldapadmin（Keycloak LDAP 依赖，但镜像源写的是已删的 `30090`） |
| 2026-12-13 | **目录重构：56 篇全部迁入「域 / 产品 / 类型」三层结构** | 原按主题建的 `01-入口与网络`…`08-服务网格` 七个平铺目录，一篇文档同时讲三四个组件，按服务找无从下手。新结构固定四段 `docs/<域>/<产品>/<类型>/<文档>.md`（类型只有 install / upgrade / rollback / design / runbook / config 六类），域为 `00-规范`、`10-平台基础`、`20-入口与安全`、`30-交付流水线`、`40-可观测`、`50-业务与组件`、`60-服务网格`。**三种检索维度只让目录承担"归属"一种**：按环境用本文件「索引二」的环境矩阵（基础设施单套、业务按 ns 隔离，复制四份没有意义），按类型用类型子目录 + 「索引三」汇总表；强行做环境维度会得到 4×N 个空壳目录。**执行**：`scripts/docs/70-migrate-docs.ps1`（`-Plan` 只读 / `-Execute` 落地，先在本机副本演练到 0 ERROR 才动真目录），56 篇迁移、16 个文件的相对链接重写、7 个旧域目录清理，文件总数 95→95 无丢失；`72-inject-frontmatter.ps1` 给 56 篇补 `service/type/env/version/owner/updated`；26 个产品 README 含快速信息表 + 环境矩阵 + 按类型分组的文档索引 + 缺口清单。**校验**：`scripts/docs/71-docs-audit.ps1` 做 8 组检查（front-matter、status 与位置一致性、类型目录合规、README 存在、install/rollback 缺口、死链、过期、命名），结果 **ERROR 0 / WARN 11**，11 条全部是"有 install 无 rollback"的内容缺口，不是结构问题。**两条踩过的坑**：①审计和迁移一度把代码块里的正则 `[a-z0-9.-]{0,51}` 当成 Markdown 链接，加剥离围栏/行内代码的处理才干净；②按"文档里出现次数最多的域名"抓入口会把 jenkins 抓成 `sonar.corp.local`，改成只认同名候选 `jenkins.corp.local` / `kubectl -n jenkins`，命中才填。规范见 [`00-规范/文档归档架构规范.md`](00-规范/文档归档架构规范.md)，模板见 [`00-规范/模板/文档模板.md`](00-规范/模板/文档模板.md)。迁移前完整备份在 `.tmp/docs-backup-20261213-223502/docs` |
| 2026-12-14 | **企业微信通道整体下线（清单 + 集群资源 + 路由 + 文档）** | 删除 `manifests/monitoring/42-wechat-bridge.yaml`、Deployment/Service/ConfigMap 三层资源、AM 的 `wechat-ops` receiver 与 `Watchdog`/`critical` 两处 `continue: true` 子路由、`07-配置/企业微信告警接入教程.md`；AM 侧 `amtool check-config` 4→3 receivers，reload 后 0 error。原因：与钉钉功能重叠、`WECHAT_WEBHOOK_URL` 从未配置（bridge 只打日志返回 200），却让每条 critical 白走一遍无用路由。同步改写 16 篇文档与 6 个脚本的指向；`50/51` 两个历史迁移脚本加「勿再执行」提示（会把 wechat 路由写回去导致 AM 拒绝加载）|
| 2026-12-14 | **告警链路心跳 `Watchdog` 删除（规则 + 路由 + 12 篇文档）** | 删除 `31-corp-rules.yaml` 的 `corp-heartbeat` 组（单条 `Watchdog`，`expr: vector(1)`）与 `40-alertmanager.yaml` 的 `alertname="Watchdog"` 专用子路由（`group_wait 5s` / `repeat_interval 1h`）。规则 13 组 67 条 → **12 组 66 条**；AM `amtool check-config` 3 receivers / 0 error。实测：重启后 `/api/v1/rules` 无 `corp-heartbeat`，等过 5 分钟 stale 窗口后 `ALERTS{alertname="Watchdog"}` 返回 `[]`、AM `/api/v2/alerts` 返回 `[]`、**firing 0 条**。删除理由：它 100% 时间 firing，是 Grafana 告警面板和每次巡检里擦不掉的噪音；真正的链路故障由 `AlertmanagerDown` 兜底。要验证链路改用一次性 `amtool alert add TestHeartbeat`，不再加回规则。同步改写 prometheus / alertmanager / design / gateway / release 共 12 篇文档的现状数字与判断依据 |
| 2026-12-15 | **抓取全部改服务发现：19 个 static job → kubernetes_sd_configs，顺手补上 coredns 盲区** | 改造前一半 job 用 `static_configs` 写死地址，其中 **3 处直接写死节点 IP**（kubelet/cAdvisor `192.168.200.12:10250`、otel-spanmetrics `:8890`）。后果是节点换 IP、组件换端口、多副本扩容全靠人记得改，忘了就静默漏采。按 role 分类改造：①`kubelet`/`kubelet-cadvisor` → **`role: node`**（`__address__` 用 `${1}:10250` 补端口，`instance` 自动变成节点名 `pxe-boot-test-1`）；②`otel-spanmetrics` → **`role: pod` + `app=otel-collector`** 过滤（hostNetwork 下 pod IP 即节点 IP，按 label 过滤保证"只有真跑了 collector 的节点才抓"）；③其余 18 个（ksm / node-exporter / coredns / alertmanager / ingress-nginx / istiod / grafana / keycloak / jenkins / jaeger / thanos×4 / minio / argocd×3 / kube-apiserver）→ **`role: endpoints`** + `{service_name};{port_name}` 精确过滤；④`prometheus`、`thanos-sidecar` 保留 `localhost`（抓同 Pod 的自己，SD 无意义）。**顺手修掉一个真实盲区**：`coredns` 2 副本但走 svc 只抓到 1 个后端，改 endpoints 后 2 个都在抓。**踩的坑（已写进文档）**：`role: endpoints` **没有** `__meta_kubernetes_endpoint_port_number`，只有 `port_name`；一开始给 ingress-nginx 按端口号 10254 过滤 → 该 job 全被静默 drop（`activeTargets` 里一条没有、`up` 里也看不出异常，只能翻 `droppedTargets`），改成 `port_name=metrics` 后恢复。另：`kubectl get svc` 的 PORT 列不显示端口名（ingress-nginx 显示 `80/443/10254` 全无名，endpoints 里其实是 `http/https/metrics`）。**实测**：target 47→**48 / 26 job / 0 个非 up**；规则 13 组 74 条不变。**一次性代价**：给 kubelet/cAdvisor 加 `node` 标签属标签集变更，同一指标新旧两套并存（`container_cpu_usage_seconds_total` 无 node 359 条 + 有 node 359 条），head 序列 14.2 万→**26.1 万**，约 1~2 小时 head 压实后回落。文档：`prometheus-运维手册` 新增 §5.4（SD 选型表 + 三个坑），同步 8 篇文档的 47→48 |
| 2026-12-15 | **Prometheus 配置热加载上线（config-reloader sidecar），终结"改一句规则就重启"** | 推翻 12-14 那条"ConfigMap 更新后必须 `rollout restart`"的结论的一半：**能力一直在，缺的是触发器**。`--web.enable-lifecycle` 早就开着，手动 `POST /-/reload` 实测 `HTTP/1.1 200 OK` 且日志有 `Completed loading of configuration file`。真正的根因是 ConfigMap 走 **atomic-writer** 挂载：kubelet 更新时新建 `..2026_12_15_04_13_37.xxx/` 再把 `..data` 软链原子指过去，`prometheus.yml` **这个软链本身的 mtime 不变** → Prometheus 内建 file watcher 的 inotify 收不到任何事件。因此添了一个 `config-reloader` sidecar（复用 prometheus 镜像自带 busybox 的 `md5sum`/`wget`，不引入新镜像），每 15s 对 `prometheus.yml` + `corp-rules.yml` 取 md5，变化后稳 2s 再复核一次，然后 `wget --post-data='' http://127.0.0.1:9090/-/reload`。**实测闭环**：加临时 `job_name: reload-probe` → 30s 后 `/api/v1/status/config` 出现该 job（Pod 未重建，仍是 `prometheus-59d786f7d4-mk8n5`）；删掉 → 75s 后消失；reloader 日志两条 `config changed -> reload: HTTP/1.1 200 OK`（04:19:11 / 04:20:43）。**回归**：规则 13 组 74 条（70 告警 + 4 recording）、target 47 / 26 job 全 up、firing 0、sidecar 占用 1m CPU / 0Mi。**验证踩的两个坑**：①`/api/v1/status/config` 返回的是解析后**重新序列化**的 YAML，注释必丢，拿它 grep 注释会得出"reload 没生效"的假结论；②`prometheus_config_last_reload_successful=1` 只代表"最后一次语法没问题"，不代表新内容已加载。代价：引入 sidecar 属 Pod 模板变更，`strategy: Recreate` 下重建了一次（抓取中断约 40s），**之后改 CM 都不再中断**。文档：重写 `prometheus-运维手册` §5（含三条坑与"什么情况才要重启"对照表），同步修正其 `20-prometheus-config.yaml`→`30-prometheus.yaml`、保留期 `1w`→`3d`、序列 18.7 万→14.2 万、target 41→47 等过时数字，改 `thanos-运维手册` §10 |
| 2026-12-14 | **补齐 Thanos 存储层采集（此前完全盲区）+ 新看板** | 体检发现 22 个抓取 job 里**一条 thanos 指标都没有**：sidecar 停止上传 = 30 天归档静默断流、compactor 熔断、store 加载为 0，这三种都`up=1`，`TargetDown` 永远发现不了。改动：①`30-prometheus.yaml` 新增 **5 个 job**（`thanos-sidecar` 走 `localhost:10902`、`-query`/`-store`/`-compactor` 走各自 svc、`minio` 走 `/minio/v2/metrics/cluster`），四个组件**故意拆独立 job**——`thanos_status` 自带 `component="compact"`，统一加 component 标签会把它挤成 `exported_component`；②`32-minio.yaml` 加 `MINIO_PROMETHEUS_AUTH_TYPE=public`（原端点 403，只有这个方式能免鉴权抓，端点仍只在 ClusterIP）；③`31-corp-rules.yaml` 新增 **4 条告警**（`ThanosBucketUploadStalled` 3h / `ThanosCompactorHalted` / `ThanosCompactorFailing` / `ThanosStoreBlocksEmpty`），`up=0` 不重复加（`TargetDown` 已覆盖）；④新看板 **`thanos-storage`（uid 同名，47 面板 / 6 节）**，源 `manifests/monitoring/grafana-dashboards/thanos-storage.json`。实测：target 42→**47**、job 22→**26**、序列 135,727→**141,801**、`up{job=~"thanos-.*\|minio"}` **5/5 全 1**、MinIO 桶 **3.85 GB** / 可用 22.3 GB / health=1、规则 **13 组 74 条（70 告警 + 4 recording）**、看板 **12 张**、firing **0 条**。踩坑记录：ConfigMap 更新后 Prometheus **不会**热加载（`--config.file` 是 symlink，inotify 不触发），必须 `rollout restart deploy/prometheus`（**已于 2026-12-15 用 config-reloader 解决**）|
| 2026-12-15 | **sidecar 证书轮换失效：定位到主机重启引发的 SDS 半开，并补上提前预警** | 现象：11 个 sidecar 剩余时间两极分化，`argocd-repo-server` **-0.86h 已过期**，另有 4 个只剩 4.6~6.5h，而 6 个还在 21~22.7h。**六项排除**：root CA 到 2036-12-07（剩 3645 天）、信任链 4 类共 7 处 sha256 完全一致、节点时钟偏移 0 秒、istiod `restartCount=0`、全部 Pod 无 TTL 覆盖（annotation/env/MeshConfig 全是标准值）、`citadel_server_csr_count` 累计 54 / `success` 累计 54 **零失败**。**定位**：近 1 小时 `csr_count` 与 `success_cert_issuance_count` 增量都是 **0** —— istiod 根本没收到请求，不是拒绝也不是签发失败；sidecar 侧 12-14 14:00 之后**一条证书日志都没有**，只剩每 30 分钟一次的 xdsproxy 重连（那是 istiod `keepaliveMaxServerConnectionAge` 的默认行为，不是故障）；`istioctl proxy-config secret` 显示异常侧 `VALID CERT=false`。**决定性对照表**：把 pod 创建时间和证书剩余放一起，分界线正好是宿主机 `uptime -s` 给的 **2026-12-13 22:52:19** —— 重启前创建且未重建的 Pod 全部异常，重启后重建（`prod-app` 05:18、`order/api-gateway/payment` 04:59）的全部正常。**根因**：主机重启把 istiod↔pilot-agent 的 gRPC 长连接粗暴切断，xdsproxy 会重连（`proxy-status` 全 SYNCED），但 **SDS 证书通道没有重建**，进入半开状态，续期请求永远送不出去；此后只剩"证书真过期后由 Envoy 报错触发的被动续期"在工作，所以有 mTLS 流量的 Pod 很快自愈、流量少的 `argocd-repo-server` 长期停在过期。**修复**：`rollout restart` 5 个 Deployment，10 个 sidecar 全部回到 **20.8~24.0h**，istiod 近 10 分钟恢复 2 次签发，`IstioCertExpiringSoon` 立即停止 firing。**踩坑**：`dev-app/maven-demo` 滚动被 ResourceQuota 卡死（`env-quota` limits.cpu=4，已用 3300m，`maxSurge 25%` 要再起一个 2500m），临时放宽到 6 核也没绕过，最终用 `scale 0 → 1` 完成。**加固**：新增告警 `IstioCertRotateStalled`（剩余 < 6h，warning，比 critical 早 5 小时）、脚本 `scripts/istio/806-check-certs.sh`（巡检）/ `807-rebuild-stalled-sidecars.sh`（重建，支持 `--dry-run`）、排障文档《证书轮换失效排查》（四判据 + 完整证据链 + 主机重启 SOP），`istio-运维手册` 加巡检第 7 项与 §5.1「轮换停滞判据」；规则 **13 组 74 条 → 13 组 75 条（71 告警 + 4 recording）** |










