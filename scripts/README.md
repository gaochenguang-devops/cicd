# scripts/ —— 运维脚本库

按**产品**分目录，一个目录对应一个组件或一条链路。当前 **38 个目录 / 682 个脚本**（+ 本索引）。

> 2026-11-26 做过一次精简：一次性排错/取证脚本（345 个）已从目录移除。原始全量快照在 `_archive\scripts-full-backup-20261126.zip`，需要查历史取证过程时解压。
>
> 2026-12-14 做过一次归位：CI/CD 配置类目录（原 `jenkins-pipeline/`、`ci-templates/`、`repo-overlay/`）已合并到仓库的 `pipeline/`，本目录只留**可执行脚本**。

## 1. 怎么找脚本

**按产品目录找，不要按数字找。** 文件名前的数字（`120-`、`421-`、`800-`）是当年的执行批次序号，不是调用顺序，跨目录也没有可比性。判断一个脚本干什么，看文件名里的动词：`deploy`／`install`／`check`／`verify`／`fix`／`diagnose`／`audit`。

每个产品最常用的 1~4 个安装与检查脚本，已复制到 `docs/<域>/<产品>/10-脚本/`（带清单 README），查文档时不用回本目录翻。

## 2. 目录索引

| 目录 | 脚本 | 内容 |
|---|---|---|
| `gateway/` | 157 | 入口全生命周期：探测、MetalLB、证书、网关部署与重载、502/证书诊断、vhost 增改、NodePort→ClusterIP 收敛、CI 资产同步、流水线追踪 |
| `monitoring/` | 91 | Prometheus、Alertmanager、Grafana、Thanos 的部署、规则、看板、校验 |
| `jenkins/` | 84 | Jenkins 部署、JCasC、插件、OIDC、构建验证、流水线排障 |
| `mysql-ha/` | 42 | MySQL 双节点高可用方案（含 agent 与 manifests，**方案已弃用**，留档） |
| `observability/` | 37 | 看板审计与批量修复、数据源切换、面板取值校验、可观测性总验收 |
| `sonar-jfrog/` | 24 | SonarQube 与 Artifactory 部署、初始化、质量门禁、制品校验、资产盘点 |
| `pipeline/` | 23 | 交付链路回归：断言库、分阶段用例、webhook 设置、现场复位、故障恢复 |
| `argocd/` | 18 | ArgoCD 安装、接 GitLab、webhook、汉化、SSO 核查、Helm 部署、版本升级、ApplicationSet |
| `istio/` | 16 | istiod 与 ingressgateway 安装、命名空间注入、STRICT mTLS、网格验收、Kiali 接入 |
| `ldap/` | 14 | OpenLDAP 安装、探针、用户/组增删、GitLab 同步、回归 |
| `ci/` | 14 | MR 流水线 Runner、CI 变量、质量门禁、负向测试、凭据审计 |
| `backup/` | 13 | 全量备份、恢复、完整性校验、cron 安装、异地转存、演练 |
| `elk/` | 13 | 镜像与宿主准备、ELK 部署、字段映射修复、日志重采、查询语义校验 |
| `harbor/` | 11 | Helm 安装、健康检查、冒烟、Trivy 离线库、OIDC、权限修复 |
| `runner/` | 11 | GitLab Runner 注册、拉源码、推 CI、部署、镜像拉取修复、自检 |
| `k8s/` | 11 | 系统准备、kubeadm init、CNI、metrics-server 四连修、重启验收 |
| `gitops/` | 11 | 发布冻结/解冻、基线快照、replicas 忽略、回滚 |
| `gitlab/` | 10 | GitLab 安装、初始化、OIDC 切换、演示仓库、备份 |
| `keycloak/` | 10 | 部署、realm、OIDC client、组映射、客户端加固 |
| `openproject/` | 9 | 部署、LDAP 认证源、组同步、角色映射、定时任务 |
| `otel-sidecar/` | 7 | 注入 OTel sidecar、验证注入路径、按 trace id 追链路 |
| `verify/` | 7 | 三条链联合验收、Dex/RBAC 终检、全量配置导出 |
| `secrets/` | 6 | 凭据扫描、pre-commit 钩子安装、变量渲染 |
| `hpa/` | 5 | 扩缩容观察、缩容事件、配额与复测 |
| `tools/` | 5 | `ssh_exec.py` 远程执行器、`bootstrap` 分步重跑、CDP 截图、取 CA |
| `nexus/` | 4 | Nexus 部署、bootstrap 初始化、LDAP 用户导入 |
| `security/` | 4 | 侦察与安全基线审计 |
| `app/` | 4 | webapp 演示应用（对象已下线，留档） |
| `tracing/` | 3 | Jaeger 安装、域名接入、接 OTel traces |
| `docs/` | 3 | 文档迁移、文档审计、front-matter 注入 |
| `maintenance/` | 3 | ceph/podman 残留清理、sde 盘初始化、备份迁盘 |
| `aiops/` | 3 | AI 告警研判网关、诊断脚本 |
| `otel-demo/` | 3 | 演示环境截图 |
| `rancher/` | 2 | Rancher 安装、界面汉化 |
| `jfrog/` `ops/` `healthcheck/` `probe/` | 各 1 | Artifactory 中文插件、根盘清理、全栈体检、连通性探针 |

## 3. 执行约定

- **远端执行**统一走 `python scripts\tools\ssh_exec.py --script <本地脚本>`（把脚本传上去跑），不要在 PowerShell 里手拼引号
- **凭据**从仓库根 `.env` 注入；脚本内只允许 `__PLACEHOLDER__` 占位或 `$变量` 引用，pre-commit 会拦明文
- **破坏性脚本**（`restore`、`cleanup`、`reset`、`rollback`）多数支持 `--dry-run`／`--check`，先跑只读模式
- **幂等**：部署类脚本设计为可重跑；但 `kubeadm init` 类需要先 `kubeadm reset -f`

## 4. 相关位置

- 文档里随包归档的脚本快照：`docs/<域>/<产品>/10-脚本/`
- CI/CD 配置与模板（共享库、`.gitlab-ci.yml`、脚手架）：`pipeline/`
- K8s 清单：`manifests/`
