---
title: Nexus 制品仓库（Maven 依赖源）
service: nexus
type: install
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-02
---

# Nexus 制品仓库（Maven 依赖源）

> 与 Artifactory 的分工：**Artifactory 记「这次构建交付了什么」（备份/审计凭证），Nexus 是「依赖怎么被消费」（Maven 仓库本体）**。两者容器不同、路径不同、不重叠。
> 全部结论来自现场实测，标注「不要再试」的是踩过并确认走不通的路。

## 1. 现状一页纸

| 项 | 值 |
| --- | --- |
| 命名空间 | `nexus` |
| 镜像 | `192.168.200.12:30090/library/nexus3:latest`（`sonatype/nexus3` 无版本标签，只能推 `latest`） |
| Pod / Service | `nexus-*` 1/1 Running / `nexus` ClusterIP `10.109.163.229`（8081 http、8082 docker） |
| 存储 | PV `nexus-data-pv` → hostPath `/data/nexus`（10Gi，SC `local-nexus`，Retain）；容器内跑 uid/gid **200** |
| 入口 | `https://nexus.corp.local`（网关 `gateway-nginx-conf` 中新增 vhost，HTTP 200） |
| 仓库 | `maven-central`(proxy) / `maven-releases` / `maven-snapshots`(hosted) / `maven-public`(group) |
| 账号 | `admin`（口令在 `/root/.nexus.env`、本地 `.env`）；CI 用本地用户 `svc-jenkins` + 角色 `nx-maven-deployer` |
| 资源 | requests/limits：cpu 2 / mem 2560Mi；JVM `-Xms512m -Xmx1536m -XX:MaxDirectMemorySize=1024m` |
| 已验证 | Jenkins 构建 `nexus-publish-test #5` SUCCESS，产物 `com/corp/nexus-demo/1.0.5` 从 `maven-public` 回读 **200** |

## 2. 部署（可重放）

清单与脚本：`manifests/nexus/00-base.yaml`、`manifests/nexus/10-deploy.yaml`、`scripts/nexus/600-deploy-nexus.sh`。

```bash
# 服务器上
export NEXUS_IMAGE=192.168.200.12:30090/library/nexus3:latest
bash scripts/nexus/600-deploy-nexus.sh
```

脚本做三件事：`mkdir -p /data/nexus && chown 200:200`（Nexus 容器非 root，属主不对会启动即退出）→ apply 00-base → envsubst 渲染 10-deploy → `rollout status`。

网关接入（幂等，可重复执行）：

```bash
python3 scripts/gateway/450-add-nexus-vhost.py     # 备份 /root/backup-gateway-nginx-before-nexus.conf
kubectl -n gateway rollout restart deploy/gateway
```

vhost 要点：`client_max_body_size 0`（大 jar 不被 413 拦）、`proxy_request_buffering off`、读超时 600s、显式传 `Host` 与 `X-Forwarded-Proto`。

## 3. 初始化（610 / 620 脚本）

`scripts/nexus/610-bootstrap-nexus.py`：改 admin 口令 → 接受 EULA → 建 Maven 仓库（已存在则跳过）→ 配 LDAP → 建 `nx-maven-deployer` 角色与 `svc-jenkins` 用户。凭据落 `/root/.nexus.env`（600）。

`scripts/nexus/620-nexus-ldap-users.py`：按 uid 建 **LDAP 类型**用户（Nexus 不会自动建号），已建 `dev01` / `lead01` / `qa01`。

LDAP 参数（关键：**DN 相对 searchBase**）：`searchBase=dc=corp,dc=local`、`userBaseDn=ou=people`、`groupBaseDn=ou=groups`、`groupMemberFormat=uid=${username},ou=people,dc=corp,dc=local`。

认证成功判据：用错误口令调受保护接口返回 **401**，正确口令返回 **403**（403 = 认证通过但无该接口权限）；**429 = 被 Nexus 登录限流**，不是口令错。

## 4. Jenkins 集成

1. 凭据：JCasC 里新增 `usernamePassword id: nexus-deployer`（`manifests/jenkins/casc/00-credentials.yaml`），值来自 Secret `jenkins-casc-secrets` 的 `NEXUS_SVC_USER` / `NEXUS_SVC_PASS`。
2. 共享库：`jenkins-pipeline/shared-library/vars/publishToNexus.groovy`（GitLab 项目 3 `root/jenkins-shared-library` main 分支）。

```groovy
publishToNexus(appName: 'nexus-demo', version: "1.0.${env.BUILD_NUMBER}", jar: 'target/nexus-demo.jar')
```

共享库做的事：写一个最小 `pom.xml` → curl PUT jar 与 pom 到 `maven-releases`（或 `maven-snapshots`，看版本号是否含 SNAPSHOT）→ 从 `maven-public` 回读 pom 校验 200。

- Agent 内用 Service DNS `http://nexus.nexus.svc.cluster.local:8081` + 显式 `Host: nexus.corp.local`（agent 不解析 `*.corp.local`，走域名会失败）。
- 自测任务 `nexus-publish-test` 已跑通；**业务流水线 `maven-demo-pipeline` 也已接入**：`Jenkinsfile` 第 ⑦ 阶段（原 ⑦/⑧/⑨ 顺延为 ⑧/⑨/⑩）调用 `publishToNexus`，实测构建 **#61 SUCCESS**，产物 `com/corp/maven-demo/1.0.61-1649d6bd59f0` 已进 `maven-releases`。

**不要再试**：`mvn deploy` 需要 agent 上有 settings.xml + pom 里 distributionManagement，本环境用 curl 直传 Maven 布局更省事，效果等价。

### 4.1 LDAP 用户怎么拿到推送权限（实测结论）

Nexus 把 **LDAP 组名直接当角色 id 匹配**，所以要让某个组能推送，就建一个**同名的角色**：

| 角色 id（= LDAP 组名） | 组里的人 | 实测上传 `maven-releases` |
| --- | --- | --- |
| `developers` | dev01 | **201**（可推送） |
| `devops` | ops01/02 | 201 |
| `platform-admins` | lead01 | 201 |
| （qa 组不建同名角色） | qa01 | **403**（认证通过但无权限，符合预期） |

- 不要用 `POST /security/users` 给 LDAP 用户建号：即使 body 里写 `source=LDAP`，Nexus 也会落一条 `source=default` 的**本地影子账号**（带随机口令），接口随后再改角色会 400，且多出一个绕开 LDAP 的口令入口。已把 dev01/lead01/qa01 三条影子账号删掉。
- 角色的 `externalRoles` 字段**写不进去**（PUT 返回 204，GET 里查不到），别指望这条路。

## 5. 踩坑对照表（都实测过）

| 现象 | 真实原因 | 正确做法 |
| --- | --- | --- |
| `GET /service/rest/v1/security/users/admin` → 405 | 该路径没有 GET | 探活用 `GET /service/rest/v1/status/check` |
| 改口令 `PUT .../users/admin/change-password` → 415 | 只收 text/plain | body 传裸口令，`Content-Type: text/plain` |
| 所有仓库读写 → 403「You must accept the EULA」 | EULA 未接受 | `POST /system/eula` 且**回传 disclaimer 原文**，只发 `accepted` 会 500 |
| `POST /security/ldap` → 400 must not be null | 少 `searchBase` / `connectionRetryDelaySeconds` / `maxIncidentsCount` | 三个字段补齐 |
| LDAP 报 **error 32 No Such Object** | `userBaseDn` 写了绝对 DN，被拼成 `...,dc=corp,dc=local,dc=corp,dc=local` | 一律写相对 DN（`ou=people`） |
| `PUT /security/ldap/corp-ldap` → 400 | 把 GET 回来的整个对象回传 | 只发精简字段 + `id`（取自 GET） |
| 上传 `.../1.0.0/x.txt` → 400 Invalid mavenPath | Maven2 布局要求文件名 `<artifactId>-<version>.<ext>` | 传 `demo-1.0.0.jar`，不要用源文件名 |
| 同版本重复上传 → 409 | `maven-releases` 的 writePolicy 是 **ALLOW_ONCE** | 版本号带构建号，或改用 snapshots |
| 共享库上传 URL 里出现字面量 `$2` | 整条 URL 用单引号包住，shell 不展开变量 | URL 用双引号，`$2` 转义成 `\$2` |
| Jenkins `createItem` → 500 SAXParseException | Job XML 里裸 `&&` / `>` | 转义成 `&amp;&amp;` / `&gt;`，且 crumb 要与 cookie 同会话 |

## 6. 日常运维

```bash
# 看某个坐标有哪些版本
curl -s -u "$NEXUS_ADMIN_USER:$NEXUS_ADMIN_PASS" -H 'Host: nexus.corp.local' \
  "http://10.109.163.229:8081/service/rest/v1/search?repository=maven-releases&name=nexus-demo"

# 删一个版本的制品（先查 asset id）
curl -X DELETE -u "$NEXUS_ADMIN_USER:$NEXUS_ADMIN_PASS" -H 'Host: nexus.corp.local' \
  "http://10.109.163.229:8081/service/rest/v1/assets/<asset-id>"
```

- 数据都在 `/data/nexus`，备份该目录即可（Nexus 运行时直接 tar 不可靠，建议先 `scale deploy/nexus --replicas=0`）。
- 登录被限流（429）时等几分钟再试，不要连点；本地用户与 LDAP 用户共用同一限流。
- Nexus 自身不要挡在 `maven-public` 前面做认证，CI 用 `svc-jenkins` 直接读 group 仓库。

## 7. 已知边界

- ~~业务流水线接入~~ 已完成：`maven-demo-pipeline` 第 ⑦ 阶段发布到 Nexus，构建 #61 实测通过。
- ~~LDAP 用户角色授予~~ 已解决：靠「角色 id = LDAP 组名」映射，见 4.1。
- Nexus 实例是单副本 + hostPath，节点故障不可用；上生产需换 PVC/对象存储并考虑 HA。
- 客户端要访问 `https://nexus.corp.local` 仍需在本机 hosts 加 `192.168.200.210 nexus.corp.local`（服务器侧已加）。
