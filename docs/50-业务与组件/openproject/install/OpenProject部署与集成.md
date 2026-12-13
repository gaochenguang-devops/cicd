---
title: OpenProject 部署与集成（工单/项目管理系统）
service: openproject
type: install
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-11
---

# OpenProject 部署与集成（工单/项目管理系统）

> 一句话：在单节点集群里跑起一个**免费可商用**的项目/工单系统 OpenProject 15.5.1（社区版），
> 用 LDAP 复用 corp.local 账号登录，用 Jenkins 把构建结果回写到工单，
> 并把 Keycloak SSO / LDAP 组同步 / GitLab 原生集成这三项**企业版功能**的免费替代方案落到了实处。

最后更新：2026-12-01

---

## 0. 先看结论：哪些能用，哪些不能（别踩坑）

| 需求 | 社区版（我们装的） | 说明 |
| --- | --- | --- |
| 工单 / 任务 / 甘特 / 看板 / Wiki / 会议 | ✅ 可用 | 社区版核心 |
| LDAP **用户登录**（账号来自 corp.local） | ✅ 可用 | 我们已配好，用户首次登录自动建号 |
| Jenkins 构建结果回写工单 | ✅ 可用 | 走 API v3，自带共享库步骤 `notifyOpenProject` |
| **Keycloak 单点登录（OIDC）** | ❌ 企业版功能 | 代码里有开关，`EnterpriseToken.allows_to?(:openid_connect)` 实测为 `false`，配了也不生效 |
| **LDAP 组自动同步**（原生） | ❌ 企业版功能 | `ldap_groups` 同样为 `false`；改用 530（组）+ 540（组→项目角色）两个脚本，已装 cron |
| **GitLab 原生仓库集成** | ❌ 企业版功能 | `gitlab_integration` 为 `false`；改用「Jenkins 回写评论 + GitLab 提交链接」 |
| 12 项以上报表、基线、团队计划等 | ❌ 企业版 | 社区版够跑 CI/CD 关联的工单闭环 |

实测命令（在 web Pod 里跑）：

```bash
kubectl -n openproject exec deploy/openproject-web -- \
  bundle exec rails runner 'p OpenProject::VERSION::STRING; p EnterpriseToken.allows_to?(:openid_connect)'
# => "15.5.1" ; false
```

**所以：想免费又要 KC 登录页 → 做不到；要「一套账号」→ 用 LDAP 直连即可（本方案已落地）。**

---

## 1. 部署形态

```
浏览器 ──> gateway(nginx, 192.168.200.210:443) ──> svc openproject-web:80 ──> Pod 8080
                                                        │
        ┌───────────────────────────────────────────────┼──────────────────────┐
        │                                               │                      │
   openproject-db(PG16, 5Gi PV)              openproject-cache(memcached)   openproject-worker / cron
        │                                                                     │
   /data/openproject/pg                                              /data/openproject/assets (4Gi PV)
```

| 组件 | 镜像 | 资源 |
| --- | --- | --- |
| web | `harbor.corp.local/library/openproject:15-slim` | req 200m/1Gi，lim 2/2Gi |
| worker | 同上，`./docker/prod/worker` | req 100m/512Mi |
| cron | 同上，`./docker/prod/cron` | req 50m/256Mi |
| db | `harbor.corp.local/library/postgres:16` | req 100m/256Mi |
| cache | `harbor.corp.local/library/memcached:1.6-alpine` | 64Mi |

清单在 `manifests/openproject/`，一次性脚本在 `scripts/openproject/`。

---

## 2. 傻瓜式部署（重装/迁移照抄）

```bash
# 0) 前置：镜像已在 Harbor（library/openproject:15-slim、library/memcached:1.6-alpine、library/postgres:16）
# 1) 数据目录（hostPath PV，属主必须对，否则 Pod 起不来）
mkdir -p /data/openproject/{pg,assets}
chown -R 999:999 /data/openproject/pg    # postgres 在容器里是 uid 999
chown -R 1000:1000 /data/openproject/assets  # openproject 应用是 uid 1000

# 2) 一键部署（自动生成密钥到 /root/.openproject.env，重跑复用）
cd /root/cicd
bash scripts/openproject/500-deploy-openproject.sh

# 3) 看结果
kubectl -n openproject get pods          # 期望：db/cache/web/worker/cron 全 Running，seed 为 Completed
```

脚本内部顺序：命名空间 → Secret/ConfigMap → PV/PVC → db+cache → **seed Job（建表+初始化数据+管理员）** → web/worker/cron。

> 关键坑：`hostPath` 不认 `fsGroup`，目录属主必须在宿主机上 chown，否则容器里报
> `mkdir: cannot create directory '/var/lib/postgresql/data': Permission denied`（我们踩过）。

管理员账号：`admin`，口令在服务器 `/root/.openproject.env` 的 `OP_ADMIN_PASS`（600 权限）。

---

## 3. 入口：加一个 corp.local 域名

网关是 `gateway` 命名空间里的 nginx，配置整份放在 ConfigMap `gateway-nginx-conf`（不是宿主机 nginx）。

```bash
cd /root/cicd
python3 scripts/gateway/440-add-openproject-vhost.py       # 幂等插入 server 段，自动备份旧配置
kubectl -n gateway create configmap gateway-nginx-conf \
  --from-file=nginx.conf=/tmp/nginx.conf --dry-run=client -o yaml | kubectl apply -f -
kubectl -n gateway rollout restart deploy/gateway
kubectl -n gateway exec deploy/gateway -- nginx -t         # syntax is ok
```

客户端（自己的电脑）hosts 加一行：

```
192.168.200.210 openproject.corp.local
```

浏览器打开 `https://openproject.corp.local` → 中文登录页（默认语言已设为 `zh-CN`）。

---

## 4. LDAP 登录（社区版可用，已落地）

`corp.local` 的 OpenLDAP 就是唯一账号源，OpenProject 直接对它做 bind，不走 Keycloak。

已建认证源（`scripts/openproject/510-ldap-authsource.rb`）：

| 项 | 值 |
| --- | --- |
| 名称 | `corp-ldap` |
| 服务器 | `192.168.200.12:389`（plain_ldap） |
| Bind DN | `cn=admin,dc=corp,dc=local` |
| 用户 Base | `ou=people,dc=corp,dc=local` |
| 属性映射 | uid / givenName / sn / mail |
| 首次登录建号 | 开（`onthefly_register=true`） |

重放/改配置：

```bash
POD=$(kubectl -n openproject get pod -l app=openproject-web -o jsonpath='{.items[0].metadata.name}')
kubectl -n openproject cp scripts/openproject/510-ldap-authsource.rb openproject/$POD:/tmp/510.rb
kubectl -n openproject exec $POD -- env LDAP_BIND_PASS='<LDAP_ADMIN_PASS>' \
  LDAP_TEST_UID=dev01 LDAP_TEST_PASS='<用户初始口令>' bundle exec rails runner /tmp/510.rb
```

实测结果：`ldap_auth_test(dev01)` 返回建好的 User 对象（登录名 dev01、姓名「陈 开发」、语言 zh-CN），
说明 LDAP bind + 首次自动建号都通。

> 用户第一次在浏览器登录后才会出现在 OpenProject 用户表里——这是社区版机制，不是 bug。

---

## 5. Keycloak SSO：为什么没接（以及怎么办）

- OpenProject 的 OIDC 提供商是**企业版**能力：环境变量 `OPENPROJECT_OPENID__CONNECT_*` 在社区版里
  被 `EnterpriseToken` 拦住，登录页不会出现「用 Keycloak 登录」按钮。
- 免费替代：**LDAP 直连**（本方案已做）。Keycloak 的 corp realm 本身也是联邦同一套 LDAP，
  所以「一套账号到处用」的目标已经达到，只是登录页不是 KC 的。
- 如果一定要 KC 登录页：只能买企业版授权，或换支持 OIDC 的开源替代（如 GLPI/Redmine+插件/Plane）。

```bash
# 自证命令（改完环境变量也不会生效的那种"死开关"）
kubectl -n openproject exec deploy/openproject-web -- \
  bundle exec rails runner 'p EnterpriseToken.allows_to?(:openid_connect)'
```

---

## 6. LDAP 组同步：用脚本补上企业版能力

社区版没有 `Administration → LDAP group sync`，我们用 `scripts/openproject/530-ldap-group-sync.py`
把 `groupOfNames` 同步成 OpenProject 用户组（走 API v3，纯免费）：

```bash
export OPENPROJECT_URL=https://openproject.corp.local
export OPENPROJECT_TOKEN=<svc-jenkins 的 API token>
export LDAP_BIND_PASS='<LDAP_ADMIN_PASS>'
python3 scripts/openproject/530-ldap-group-sync.py            # 应用
DRY_RUN=1 python3 scripts/openproject/530-ldap-group-sync.py  # 只看差异
```

实测输出（首次运行，5 个组全部同步）：

```
LDAP 组 5 个，OP 用户 4 个，OP 组 5 个
同步组 developers: 成员=['dev01'] 未建号=['dev02','dev03','dev04','dev05'] (HTTP 200)
同步组 devops: 成员=[] 未建号=['ops01','ops02'] (HTTP 200)
...
```

规则：**只同步已经登录过（已建号）的用户**，未登录的人先记在「未建号」里。

### 6.1 组 → 项目角色（只同步组还不够，权限在这一步才生效）

组成员本身不带来项目权限，还得把「组」加成项目成员并挂角色。
`540-map-groups-to-roles.py` 负责这层绑定，映射表是同目录的 `ldap-group-roles.json`：

```json
{
  "project": "demo",
  "bindings": [
    { "ldap_group": "platform-admins", "roles": ["project_admin"] },
    { "ldap_group": "devops",          "roles": ["member"] },
    { "ldap_group": "developers",      "roles": ["member"] },
    { "ldap_group": "qa",              "roles": ["member"] },
    { "ldap_group": "test",            "roles": ["reader"] }
  ]
}
```

```bash
export OPENPROJECT_TOKEN=<svc-jenkins 的 API token>
python3 scripts/openproject/540-map-groups-to-roles.py           # 应用
DRY_RUN=1 python3 scripts/openproject/540-map-groups-to-roles.py # 只看差异
```

三个关键点：

- **principal 用「组」而不是人**。530 只管组里有哪些人，540 只管组在项目里是什么角色。
  于是 LDAP 加人 → 组里加人 → 项目权限自动生效，不需要再动 540。
- **角色名是本地化的**（中文界面叫「项目管理员/成员/阅读者」），脚本按中英文别名匹配、
  再用 id（11/9/10）兜底，换界面语言也不会解析失败。
- 重复执行安全：角色一致就打印「跳过」，不会产生重复成员。

实测（2026-12-01，demo 项目原本 0 个成员）：

```
项目 demo(id=3) 现有成员 0 个；映射 5 条
+ platform-admins 加入项目，角色 ['项目管理员']
+ devops 加入项目，角色 ['成员']
+ developers 加入项目，角色 ['成员']
+ qa 加入项目，角色 ['成员']
+ test 加入项目，角色 ['阅读者']
完成：新增 5，更新 0，跳过 0
```

**继承验证**（这一步才是真凭据）：`dev01` 在项目里的直接成员记录为 0 条，
`roles_for_project` 仍返回「成员」——说明权限确实是通过 developers 组继承的。

### 6.2 定时同步（已装成 cron，幂等）

```bash
bash scripts/openproject/sync-groups.sh        # 530 + 540 顺序跑一遍
bash scripts/openproject/550-install-cron.sh   # 装成每小时第 17 分钟执行
```

- 凭据集中放 `/root/.op-sync.env`（权限 600，含 URL / token / LDAP bind），脚本不硬编码密码。
- 日志 `/var/log/openproject-sync.log`；已实测手工执行时 5 个组、5 条映射全部「跳过」，
  证明不会重复写。
- 卸载：`crontab -l | grep -v sync-groups.sh | crontab -`。

---

## 7. Jenkins 联动（已端到端验证）

思路：OpenProject 社区版没有 Jenkins 插件，但 API v3 免费，所以
**提交信息里写 `OP#37` → 流水线跑完 → 自动在该工单下评论构建结果**。

### 7.1 组成

| 件 | 位置 | 说明 |
| --- | --- | --- |
| 服务账号 | OpenProject `svc-jenkins`（admin） | 口令在本地 `.env` 的 `OPENPROJECT_SVC_PASS` |
| API token | Jenkins 凭据 `openproject-token`（JCasC 管理） | 值来自 K8s Secret `jenkins-casc-secrets` 的 `OPENPROJECT_API_TOKEN` |
| 共享库步骤 | `vars/notifyOpenProject.groovy`（GitLab `root/jenkins-shared-library`） | 解析 `OP#id`，curl 回写评论 |
| 流水线阶段 | `demo-maven/Jenkinsfile` 第 ⑨ 段 | 默认开启，`OPENPROJECT_ENABLED=false` 可关 |

### 7.2 三个必踩的坑（我们都踩完了，写下来省你时间）

1. **没装 HTTP Request 插件** → `No such DSL method 'httpRequest'`；改用 agent 自带的 `curl`。
2. **OpenProject 校验 Host** → 直接打 Service DNS 报 `Invalid host_name configuration`；
   必须显式带 `-H 'Host: openproject.corp.local'`。
3. **HTTPS 模式强制跳转** → 直接打 `http://` 会 308；带上 `-H 'X-Forwarded-Proto: https'`，
   或用 `https://` + `-k`（Service 只有 80，我们最终用前者）。

### 7.3 验证方式（不用等整条流水线）

Jenkins 上留了一个自检任务 `op-notify-test3`（Pipeline，`node('maven')`），
里面 `withEnv` 造假数据后调 `notifyOpenProject(wpIds:'37')`：

```
[OpenProject] 工单 #37 已回写评论（HTTP 201）
Finished: SUCCESS
```

工单 37 的 Activities 从 1 条变成 2 条，评论内容带分支/提交/镜像/流水线链接。

### 7.4 业务里怎么用

提交信息里写工单号即可，例：

```bash
git commit -m "fix(order): 修复重复下单 OP#37"
git push origin main        # webhook 触发构建 → 构建结束自动回写 #37
```

---

## 8. GitLab 联动：原生集成是企业版，我们用链接替代

- 原生「Administration → GitLab」需要 `gitlab_integration`（企业版），社区版配不出来。
- 免费替代（已生效）：Jenkins 回写评论时带 `- GitLab: http://192.168.200.12/root/demo-maven/-/commit/<sha>`，
  工单里点一下就能跳到对应提交；反向在 GitLab 提交里写 `OP#37`，两边靠工单号对齐。
- 想要「提交自动关联工单、MR 状态回写」的完整体验，只有企业版或自研 webhook 服务；
  自研服务的接口就是本文第 7 节的 API v3。

---

## 9. 日常运维手册

```bash
# 状态
kubectl -n openproject get pods,svc,pvc
kubectl -n openproject logs deploy/openproject-web --tail=100

# 重启单个组件（不要删 PVC）
kubectl -n openproject rollout restart deploy/openproject-web

# 进容器跑 Rails（改配置、查数据都靠它）
kubectl -n openproject exec -it deploy/openproject-web -- bundle exec rails console

# 备份（PG 逻辑备份 + 附件目录）
kubectl -n openproject exec deploy/openproject-db -- \
  pg_dump -U openproject openproject | gzip > /data/backups/openproject-$(date +%F).sql.gz
tar czf /data/backups/openproject-assets-$(date +%F).tar.gz -C /data/openproject assets

# 升级：换镜像 tag → 重跑 seed Job（会自动 migrate）→ 滚动更新
# kubectl -n openproject set image deploy/openproject-web web=...:15-slim
```

资源占用实测（单节点 16C/31G）：
`free -g` 剩余约 8~9G，`df -h /` 剩余约 11G —— OpenProject 整套约占 2.1G 内存、3.2G 磁盘。

---

## 10. 常见故障对照表

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| db Pod `CrashLoopBackOff`，日志 `Permission denied` | hostPath 目录属主不对 | `chown -R 999:999 /data/openproject/pg` |
| web Pod 起不来，日志写 assets 失败 | assets 目录属主不对 | `chown -R 1000:1000 /data/openproject/assets` |
| 浏览器 421 unknown host | 网关没加 vhost | 跑第 3 节脚本 |
| 登录页能开但登录报错 | LDAP 不通 | `ldapsearch -x -H ldap://192.168.200.12:389 -D cn=admin,dc=corp,dc=local -w ... -b ou=people,dc=corp,dc=local` |
| Jenkins 回写 400 `Invalid host_name` | 缺 Host 头 | 见 7.2 第 2 条 |
| Jenkins 回写 308 | HTTPS 强制跳转 | 见 7.2 第 3 条 |
| Jenkins 回写 401 | token 没进 Secret 或 Pod 没重启 | `kubectl -n jenkins get secret jenkins-casc-secrets -o jsonpath='{.data}'`，确认有 `OPENPROJECT_API_TOKEN` |
| 工单里没人评论但构建成功 | 提交信息没写 `OP#id` | 看构建日志 `[OpenProject] 提交信息里没有 OP#<id>` |

---

## 11. 变更记录

| 时间 | 变更 |
| --- | --- |
| 2026-12-01 | 首次部署 15.5.1 社区版；加网关 vhost；LDAP 认证源；svc-jenkins + API token；Jenkins 回写步骤与自检任务；LDAP 组同步脚本 |
| 2026-12-01 | 补「组 → 项目角色」映射（540 + ldap-group-roles.json），demo 项目 5 个组按角色入组；sync-groups.sh + 每小时 cron（`/root/.op-sync.env` 600）；验证 `dev01` 无直接成员记录仍继承「成员」 |
| 2026-12-01 | 结论固化：OIDC SSO / LDAP 组同步 / GitLab 原生集成为企业版功能，社区版用 LDAP + API 脚本替代 |
