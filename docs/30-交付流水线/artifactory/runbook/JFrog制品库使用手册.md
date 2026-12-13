---
title: JFrog Artifactory 傻瓜式使用手册（本环境 192.168.200.12：30092）
service: artifactory
type: runbook
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-11
---

# JFrog Artifactory 傻瓜式使用手册（本环境 192.168.200.12:30092）

> 面向：第一次用这个制品库的人。每一步都写清"在哪台机器上点/敲什么、看到什么算成功"。
> 版本：Artifactory OSS **7.104.7**（K8s `ns artifactory`，PVC 20Gi）　写于 2026-12-01，数据均为当日实测。

---

## 0. 30 秒看懂它是什么

把它想成**公司内部的软件包网盘**：CI 每构建一次，就往里放一个"这次交付了什么"的证据包（jar + 校验文件 + 说明），以后要回滚、要审计、要给别的环境取包，都从这里拿。

它**不管镜像**。镜像在 Harbor（`192.168.200.12:30090`）；这里只放**文件类制品**（jar、zip、tar.gz、二进制）。两者别混。

---

## 1. 一页速查

| 项目 | 值 |
|---|---|
| 网页地址 | `http://192.168.200.12:30092/ui/`（备用入口 `:30100`，老式页面 `:30092/artifactory/`） |
| API 根 | `http://192.168.200.12:30092/artifactory/api/` |
| 仓库 | `build-artifacts`（业务制品，Generic 本地库）、`example-repo-local`（初始示例，可删） |
| 账号 | LDAP 账号（如 `lead01`）或本地 `admin`（口令见 `.env` 的 `ARTI_PASS`） |
| 制品路径规范 | `build-artifacts/<应用>/<分支>/<版本>/{jar, jar.sha256, build-info.json}` |
| 单文件上传上限 | **100 MB**（`fileUploadMaxSizeMb=100`，超了报 413） |
| 能改配置的账号 | 只有 `admin`。OSS 版无细粒度权限 API（返回 400 `available only in Artifactory Pro`） |
| 当前存量 | 92 个二进制 / 48.55 MB / 156 条目 |

---

## 2. 第一次登录（3 步）

1. 浏览器打开 `http://192.168.200.12:30092/ui/`。
2. 右上角 **Sign In / 登录**，填 LDAP 账号（例：`lead01` + 域口令）或 `admin`。
   - 登录页左侧有 JFrog 统一登录入口；本环境是 **LDAP 直连**，没有 OIDC。
3. 登录成功后落到 **Home（首页）**，左侧出现导航栏：`Home / Artifacts / Repositories / Builds / Administration`。

看不懂英文？两个办法（服务端没有中文语言包，只能客户端做）：

- 简单：Chrome/Edge 地址栏右侧右键 → **始终翻译此网站**。
- 更好：装仓库里的用户脚本 `scripts/jfrog/artifactory-zh.user.js`（Tampermonkey 新建脚本粘贴保存），菜单直接变中文，`Alt+J` 可关。

常用入口记三个就够：**Artifacts（找/下东西）**、**Repositories（看仓库列表）**、**Administration（建仓库/看用户/看日志）**。

---

## 3. 找东西：3 种方式，从易到难

### 3.1 点着找（推荐新手）

1. 左侧 **Artifacts**。
2. 左边树里点 `build-artifacts` → `maven-demo` → `main` → `1.0.57-326f8558384b`。
3. 右侧列表看到三个文件，就是一次构建的完整交付物：

```
maven-demo.jar          5.38 KB   ← 程序本体
maven-demo.jar.sha256   64 B      ← 校验值（一行纯 hash）
build-info.json         约 300 B  ← 这次构建的说明
```

### 3.2 搜索框

顶部搜索框输入文件名（支持通配），例如 `maven-demo.jar`、`*.sha256`，回车。结果可点进目录。

### 3.3 命令行（脚本里最常用）

```bash
# 列目录（在哪台机器都行，只要有 curl）
curl -s -u admin:'<ARTI_PASS>' \
  'http://192.168.200.12:30092/artifactory/api/storage/build-artifacts/maven-demo/main'

# 在服务器/K8s 内网也可以用 pod 直连，省一次 NodePort 跳转
kubectl -n artifactory exec deploy/artifactory -- \
  curl -s -u admin:'<ARTI_PASS>' 'http://localhost:8082/artifactory/api/storage/build-artifacts'
```

> 提示：`-u admin:'口令'` 里的单引号别省，口令里有特殊字符时会被 shell 吃掉。

---

## 4. 下载东西（3 步 + 1 步校验）

### 4.1 网页下载

点进具体文件 → 右键 **Download** 或直接点文件名。

### 4.2 命令行下载

```bash
BASE=http://192.168.200.12:30092/artifactory/build-artifacts
V=1.0.57-326f8558384b

# 下 jar（-O 保留原名，-f 失败要报错而不是写个错误页）
curl -f -u admin:'<ARTI_PASS>' -O $BASE/maven-demo/main/$V/maven-demo.jar
curl -f -u admin:'<ARTI_PASS>' -O $BASE/maven-demo/main/$V/maven-demo.jar.sha256
```

### 4.3 校验（生产取包必做）

```bash
sha256sum maven-demo.jar
# 期望：与 sha256 文件里那一行完全一致
cat maven-demo.jar.sha256
```

Windows PowerShell 版：

```powershell
(Get-FileHash .\maven-demo.jar -Algorithm SHA256).Hash.ToLower()
```

不一致就**别用**：要么下载被截断，要么包被换过，重新下并核对 `build-info.json` 里的 `sha256`。

---

## 5. 上传东西

### 5.1 网页上传（适合手工放个文件）

1. 进 **Artifacts** → 点到目标目录（例：`build-artifacts` → `demo`）。
2. 右上 **Deploy**（部署/上传）。
3. 点 **Select File** 选本地文件；**Target Path** 会自动填当前目录，可按需补子目录。
4. 点 **Deploy**。列表里出现该文件即成功。

### 5.2 命令行上传（CI 就是这个）

```bash
curl -f -u admin:'<ARTI_PASS>' -T ./maven-demo.jar \
  'http://192.168.200.12:30092/artifactory/build-artifacts/maven-demo/manual/1.0.0/maven-demo.jar'
```

`-T` 是上传，URL 末尾就是"在仓库里的最终路径"。**路径要自己写全**，不存在的目录会自动创建。

### 5.3 三条铁律

1. **单文件 ≤ 100 MB**。超了报 `413 Request Entity Too Large`，要么拆分、要么改 `fileUploadMaxSizeMb` 后重启（不推荐，生产别为一个大文件动配置）。
2. **文件路径里别用中文和空格**。UI 能显示，但脚本下载容易出编码问题；用 `应用/分支/版本/文件名` 这种结构。
3. **上传后一定读回校验**，这是流水线的做法，手工也别偷懒：

```bash
curl -s -u admin:'<ARTI_PASS>' \
 'http://192.168.200.12:30092/artifactory/api/storage/build-artifacts/maven-demo/manual/1.0.0/maven-demo.jar' \
 | grep -o '"sha256":"[a-f0-9]*"'
```

---

## 6. 看懂"这个包是谁、什么时候、哪个提交发的"

点开任意文件 → **Properties / 属性**，或直接调 API，返回长这样（真实数据）：

```json
{
  "repo": "build-artifacts",
  "path": "/maven-demo/main/1.0.57-326f8558384b/maven-demo.jar",
  "created": "2026-12-01T10:30:23.425Z",
  "createdBy": "admin",
  "size": "5386",
  "checksums": { "sha1": "bfffeb…", "md5": "f0ac11…", "sha256": "18b7782ddf80…5972" },
  "downloadUri": "http://192.168.200.12:30092/artifactory/build-artifacts/maven-demo/main/1.0.57-326f8558384b/maven-demo.jar"
}
```

同目录的 `build-info.json` 是给人看的"交付单"：

```json
{"app":"maven-demo","version":"1.0.57-326f8558384b","branch":"main","build":"57",
 "sha256":"18b7782ddf80…5972","commit":"326f8558384bad4800c9bb296d361ad29d4cf3da",
 "image":"192.168.200.12:30090/apps/maven-demo:1.0.57-326f8558384b"}
```

读法（生产排障就看这四行）：

| 字段 | 意思 | 怎么用 |
|---|---|---|
| `version` | `1.0.<构建号>-<commit 前 12 位>` | 和 Harbor 镜像 tag 一模一样，两边能对上 |
| `commit` | 完整提交号 | `git show <commit>` 看这次改了什么 |
| `build` | Jenkins 构建号 | 去 Jenkins `job/<名字>/<build>/console` 看当次日志 |
| `image` | 对应镜像 | 回滚时 `kubectl set image` 直接用它 |

---

## 7. 建仓库（只有 admin 能做；OSS 只能网页建）

**为什么只能网页**：`POST /api/repositories` 在 OSS 版返回 `400 This REST API is available only in Artifactory Pro`。

步骤：

1. **Administration → Repositories → Create Repository**（右上）。
2. 选类型，先搞清三者区别：

| 类型 | 是什么 | 本环境用不用 |
|---|---|---|
| **Local（本地）** | 自己往里放东西，真实存储 | ✅ 用（`build-artifacts`） |
| **Remote（远程）** | 代理外部源（Maven Central、npm、Docker Hub），本地缓存 | ❌ 暂不用 |
| **Virtual（虚拟）** | 把多个 Local/Remote 聚合成一个地址给客户端 | ❌ 暂不用 |

3. 包类型选 **Generic**（万能文件），填 **Repository Key**（只能用字母数字和 `-`，例：`release-binaries`），Description 写中文没关系。
4. **Create**。建完立刻能在 Artifacts 里看到。

> 想删测试仓库：Repositories 列表里勾选 → Delete。**删仓库会连内容一起删**，别点错 `build-artifacts`。

---

## 8. 账号与权限（先认清 OSS 的天花板）

- **登录方式**：LDAP 直连（同一批 `corp.local` 账号），外加本地 `admin`。
- **能写的人**：实际上只有 `admin`。普通 LDAP 用户读 200、写 403。
- **建用户/组/权限目标**：`api/security/users`、`api/security/groups` 在 OSS 全 400，只能在 **Administration → Security** 里手工点。
- **要"开发只读、运维可写"这种分级**：OSS 做不干净，需要 Pro/Enterprise。当前妥协办法是：CI 用 `admin`（凭据放 Secret），人手工看用只读 LDAP 账号。

给新同事开权限的最小动作：

1. LDAP 里已经有账号（`phpLDAPadmin :8090`，见《LDAP新增用户手册》）。
2. 让他直接登录 Artifactory —— LDAP 直连，**不需要在 Artifactory 里建用户**。
3. 默认匿名/普通用户只读，够用。

---

## 9. CI 里怎么用（照抄现有实现）

### 9.1 Jenkins（主流水线 ⑤ 段）

共享库 `jenkins-pipeline/shared-library/vars/publishArtifact.groovy` 已经封好，Jenkinsfile 里只写一行：

```groovy
env.ARTIFACT_PATH = publishArtifact(
    appName : 'maven-demo',
    version : env.IMAGE_TAG,     // 1.0.57-326f8558384b
    jar     : 'target/maven-demo.jar',
    branch  : env.APP_BRANCH,    // main / dev / test
    image   : env.IMAGE_FULL)
```

它内部做四件事：算 sha256 → 推 jar / .sha256 / build-info.json → 读回校验 → 打印路径。

### 9.2 GitLab CI（podinfo）

`.gitlab-ci.yml` 里 `ci/publish-artifact.sh`，用项目变量 `ARTIFACTORY_USER/PASSWORD`，逻辑同上。

### 9.3 新项目接入，抄这三行就够

```bash
SHA=$(sha256sum app.jar | awk '{print $1}')
curl -f -u "$ARTI_USER:$ARTI_PASS" -T app.jar \
  "$ARTI_HOST/artifactory/build-artifacts/<应用>/<分支>/<版本>/app.jar"
echo "$SHA" > app.jar.sha256
```

---

## 10. 命令行小抄（一页带走）

```bash
# ===== 变量 =====
ARTI=http://192.168.200.12:30092/artifactory
U=admin; P='<ARTI_PASS>'

# 服务活着吗（200 = OK）
curl -s -o /dev/null -w '%{http_code}\n' -u $U:$P $ARTI/api/system/ping

# 版本
curl -s -u $U:$P $ARTI/api/system/version

# 仓库清单 / 容量
curl -s -u $U:$P $ARTI/api/repositories
curl -s -u $U:$P $ARTI/api/storageinfo

# 列目录（含子项 uri/size/lastModified）
curl -s -u $U:$P $ARTI/api/storage/build-artifacts/maven-demo/main

# 单个文件元数据（含 checksums/downloadUri）
curl -s -u $U:$P $ARTI/api/storage/build-artifacts/maven-demo/main/1.0.57-326f8558384b/maven-demo.jar

# 下载 / 上传 / 删除
curl -f -u $U:$P -O $ARTI/build-artifacts/maven-demo/main/1.0.57-326f8558384b/maven-demo.jar
curl -f -u $U:$P -T ./x.zip $ARTI/build-artifacts/demo/x.zip
curl -f -u $U:$P -X DELETE $ARTI/build-artifacts/demo/x.zip

# 按文件名搜（GAVC 之外的通用搜索）
curl -s -u $U:$P "$ARTI/api/search/artifact?name=maven-demo.jar&repos=build-artifacts"
```

可选：**jfrog CLI**（比 curl 好读，OSS 可用 basic auth）

```bash
# 安装（服务器 Linux x86_64）
curl -fL https://install-cli.jfrog.io | sh

# 配置（一次）
jf config add artifactory --artifactory-url=http://192.168.200.12:30092/artifactory \
  --user=admin --password='<ARTI_PASS>' --interactive=false

# 常用
jf rt ping
jf rt u ./x.zip build-artifacts/demo/
jf rt dl build-artifacts/maven-demo/main/1.0.57-326f8558384b/maven-demo.jar
jf rt s "build-artifacts/*.jar"
jf rt del build-artifacts/demo/x.zip
```

---

## 11. 故障速查表

| 症状 | 原因 | 修法 |
|---|---|---|
| `401 Unauthorized` | 没带凭据 / 口令错 | `-u user:pass`；确认口令里特殊字符用单引号包住 |
| `403 Forbidden` | 用普通 LDAP 账号做写操作 | 写操作用 `admin`（OSS 来不及做细分权限） |
| `400 This REST API is available only in Artifactory Pro` | 用了 Pro 才有的接口（建仓库/用户/组、改仓库配置） | 改到网页上做，或升 Pro |
| `413 Request Entity Too Large` | 单文件 > 100 MB | 拆包，或改 `fileUploadMaxSizeMb`（需重启，慎用） |
| `404` | 路径写错（少一层版本目录最常见） | 先列父目录 `api/storage/<...>` 确认层级 |
| UI 打不开但 API 通 | 访问的是 `:8081` 老端口 | 7.x 用 **8082**（K8s 映射 `30092`） |
| 页面一直转圈、白屏 | 浏览器缓存了旧前端 / 反代头不对 | 强刷 Ctrl+F5；确认走的是 `/ui/` |
| **Distribution / Pipelines 点了没反应** | 这两个不是 Artifactory 的功能，是平台里**另外两个产品**，本环境没部署（API 404），且 OSS 许可证也不允许 | 见 §16；不需要就别管，或用汉化脚本 `Alt+H` 隐藏入口 |
| 磁盘涨得快 | 历史版本没清理 | 见 §12 清理；`api/storageinfo` 看占用 |

---

## 12. 备份 / 清理 / 升级

- **数据在哪**：PVC `artifactory-data`（20Gi，宿主 `local-arti-data`）+ Postgres PVC `artifactory-pg`（5Gi）。**两个都要备**，只备文件不备库等于白备。
- **备份**：`kubectl -n artifactory exec deploy/artifactory -- tar czf - /var/opt/jfrog/artifactory/data/filestore > filestore.tgz`，数据库用 `pg_dump`。
- **清理**：artifactId 目录按 应用/分支/版本 分层，删旧版本直接删目录：

```bash
# 先看要删什么（别手滑）
curl -s -u admin:'<PASS>' $ARTI/api/storage/build-artifacts/maven-demo/main | grep -o '/1\.0\.[0-9]*[^"]*'
# 再删单个版本目录
curl -f -u admin:'<PASS>' -X DELETE $ARTI/build-artifacts/maven-demo/main/1.0.10
```

- **升级**：换镜像 tag → `kubectl rollout`，先确认 `artifactory-db` 兼容（7.x 大版本升级要按官方顺序）。**升级不影响已存制品**，也不会让界面变中文（本来就没有中文）。

---

## 13. 附录 A：界面中英对照（配汉化脚本一起看）

| 英文 | 中文 | 在哪 |
|---|---|---|
| Artifacts | 制品 | 左侧导航：浏览/下载 |
| Repositories | 仓库 | 左侧导航：仓库列表 |
| Deploy | 部署/上传 | 制品页右上按钮 |
| Set Me Up | 快速接入 | 仓库页：给你生成客户端配置片段 |
| Administration | 管理 | 左侧导航：建仓库/用户/日志 |
| Storage | 存储 | 管理下：容量与清理 |
| Checksums | 校验和 | 文件属性页 |
| Build Info | 构建信息 | 构建页 |
| Anonymous | 匿名访问 | 仓库权限设置 |

## 14. 附录 B：一条命令导出全部制品清单（交接/审计用）

```bash
for repo in build-artifacts; do
  curl -s -u admin:'<PASS>' "$ARTI/api/storage/$repo?list&deep=1&listFolders=0" \
    | python3 -c 'import sys,json;[print(f["uri"],f.get("size"),f.get("lastModified")) for f in json.load(sys.stdin)["files"]]'
done > artifacts-inventory.txt
```

产出一份"仓库里到底有什么"的清单，适合发给审计或做容量趋势对比。

---

## 15. 和别的系统什么关系（避免重复造轮子）

| 需求 | 用哪个 | 说明 |
|---|---|---|
| 存运行镜像 | **Harbor** `:30090` | Artifactory OSS 没有 docker registry |
| 存 jar/zip/tar 等文件 | **Artifactory** `build-artifacts` | 本文主角 |
| 漏洞扫描 | Harbor + Trivy | OSS 没有 Xray |
| 依赖代理（Maven Central 等） | 暂未做 | 要做得建 Remote 仓库，当前直连外网够用 |
| 制品部署到 K8s | Jenkins `deployService` | Artifactory 只管存，不管发 |

---

## 16. 为什么 Distribution / Pipelines 点了没反应（2026-12-01 实测）

### 16.1 结论

它们**不是 Artifactory 的功能**，是 JFrog 平台里另外两个独立产品：

| 菜单 | 产品 | 干什么的 | 本环境 |
|---|---|---|---|
| **Distribution** | JFrog Distribution（`rtfd`） | 把 Release Bundle 分发到边缘节点/多站点，做签名与发布通道 | 未部署 + OSS 无许可 |
| **Pipelines** | JFrog Pipelines（`jfpipe`） | 平台自带的 CI/CD 编排（流水线、集成、步骤） | 未部署 + OSS 无许可 |
| **Xray** | JFrog Xray | 制品漏洞/依赖扫描 | 未部署（镜像扫描已由 Harbor + Trivy 做） |

菜单还在，是因为平台 UI 是**同一套前端**，会把所有产品入口都画出来；能不能点通取决于后端有没有那个微服务。

### 16.2 证据（可直接复现）

```bash
# 1) 探测各产品端点：200/401=服务在，404=根本没有这个服务
for p in /artifactory/api/system/ping /access/api/v1/system/ping /metadata/api/v1/system/ping \
         /distribution/api/v1/system/ping /pipelines/api/v1/system/ping /xray/api/v1/system/ping; do
  printf '%-46s %s\n' "$p" "$(curl -s -o /dev/null -w '%{http_code}' -u admin:'<PASS>' http://192.168.200.12:30092$p)"
done
```

实测结果：

```
/artifactory/api/system/ping       200   ← 在
/access/api/v1/system/ping         401   ← 在（要令牌，不是坏）
/metadata/api/v1/system/ping       401   ← 在
/distribution/api/v1/system/ping   404   ← 没有这个服务
/pipelines/api/v1/system/ping      404   ← 没有这个服务
/xray/api/v1/system/ping           404   ← 没有这个服务
```

```bash
# 2) 平台当前到底注册了哪些服务：只有 jfrt/jfac/jfmd/jffe/jfob/jfevt/jftpl 七个
curl -s -u admin:'<PASS>' http://192.168.200.12:30092/router/api/v1/system/health \
 | python3 -c 'import sys,json;d=json.load(sys.stdin);print("required:",d["router"]["required_service_types"]);[print(" ",s["service_id"].split("@")[0],s["state"]) for s in d["services"]]'
```

```bash
# 3) 许可证类型：OSS —— 这两个产品在 OSS 下无论怎么装都激活不了
curl -s -u admin:'<PASS>' http://192.168.200.12:30092/artifactory/api/system/license
# {"type":"OSS","validThrough":"","licensedTo":""}
```

### 16.3 三条路，按性价比排

1. **不管它（推荐）**：不影响 Artifactory 任何功能，只是多了两个点不通的入口。
2. **眼不见**：装 `scripts/jfrog/artifactory-zh.user.js`，默认就把 Distribution / Pipelines / Xray 从导航里隐藏；`Alt+H` 可切回显示。
3. **真要用**：需要 ① 采购 Enterprise+/Enterprise X 许可；② 额外部署 `rtfd`、`jfpipe` 容器（各自要 CPU/内存/数据库，Pipelines 还要对象存储/数据库）；③ 重新按平台方式接线。单节点实验环境不值当——Pipelines 的职责 Jenkins 已经在承担，Distribution 的分发需求目前也没有。

> 同理，`Mission Control`（多站点管理）也只对企业版开放。


---

## 17. 免费版（OSS）到底能用什么、不能用什么

> 许可证：`{"type":"OSS"}`（`/artifactory/api/system/license` 实测）。OSS = 非商业免费版，**制品库本体是全的，砍的是"多站点、高可用、扫描、发布编排、企业登录"这一圈**。
> 下面"实测"列都是在本环境用 `curl` 打出来的结果，不是抄文档。

### 17.1 能用的（够一套单团队 CI 用）

| 能力 | 实测/说明 |
|---|---|
| 本地 / 远程 / 虚拟 三类仓库 | 官方矩阵：非商业版 **Included**；本环境已建 2 个 Local。注意建仓库要在 **UI** 点，`POST /api/repositories` 是 Pro 接口（400） |
| 包格式 | OSS 仅 **Maven / Gradle / Ivy / SBT / Generic**；Docker/Helm/OCI 不在 OSS（所以镜像必须留在 Harbor） |
| 制品读写 | 上传 / 下载 / 移动 / 复制 / 删除 / 批量部署 / include-exclude 规则，全可用（REST 与 CLI 都行） |
| 校验和存储 | 存储按 checksum 去重；文件属性里 sha1/md5/sha256 都有（`api/storage/...` 实测返回三个值） |
| 搜索 | **按文件名搜可用**（`/api/search/artifact?name=` 实测 200 有结果）；**AQL 可用**（实测 200 返回 items）；按 checksum 搜被锁（400 Pro） |
| REST API + jfrog CLI | 可用；`jf rt u / dl / s / del` 正常 |
| LDAP 认证 | 可用（本环境就是 LDAP 直连） |
| 角色 + 权限目标（RBAC） | 能力上有，**只能在 UI 配**；`api/security/users|groups|permissions` 全 400。本环境目前没配自定义权限目标，所以实际只有 `admin` 能写 |
| 项目（Projects） | 最多 **3 个** |
| 备份 / 邮件通知 / 免费升级 | 可用 |
| CI 集成 | 可用（Jenkins、GitLab CI 都接过） |
| 规模 | **1 台 Artifactory 服务器**，无 HA、无负载均衡、无集群 |

### 17.2 不能用的（点下去就是 400/404，不用怀疑配置）

| 能力 | 边界 | 本环境实测 |
|---|---|---|
| Xray / 漏洞扫描 / 依赖追踪 / JAS | 非商业版完全不含 | `/xray/api/v1/system/ping` → **404** |
| 仓库复制 / 联邦仓库 | Pro 起（复制）、Enterprise X 起（联邦） | `/api/replications` → **400 Pro** |
| 高可用 / 多服务器 / 存储分片 | Enterprise X 起 | 单副本，`replicas: 1` |
| 自定义仓库布局 / jar 在线签名 | Pro 起 | — |
| 构建晋级 promote / demote / 清理策略 | Pro 起 | 当前流水线用"分支目录"模拟晋级（`dev/`→`main/`） |
| Groovy 用户插件 | Pro 起 | `/api/plugins` → **400 Pro** |
| LDAP 组映射 | Pro 起（认证可以，**组不行**） | 所以权限没法按 `platform-admins` 这类组自动授予，只能一人一配 |
| SAML / OAuth / 多认证源 / NTLM | Pro 起 | 本环境用 LDAP 直连就是这个原因 |
| Webhooks | Pro 起 | 所以 CI 侧只能"推完读回校验"，拿不到 Artifactory 主动回调 |
| 按 checksum / 归档内容 / 属性 搜索 | OSS 不含 | `/api/search/checksum` → **400 Pro** |
| 云存储（S3/GCS/Azure）、冷存储 | OSS 不含 | 用本地 PVC |
| Distribution / Pipelines / Mission Control | Enterprise+ / 企业版 | 均 **404**（见 §16） |
| Vault / SCIM / 访问联邦 | Enterprise X / + | — |
| 厂商 SLA | 无 | 免费版无支持承诺，出问题自己扛 |

### 17.3 对这套环境意味着什么（一句话一条）

1. **Docker 只能放 Harbor**：OSS 的包格式里没有 Docker/OCI，这不是"没配"，是许可证边界。
2. **权限只能一人一配**：LDAP 组不映射，`platform-admins` 这种组授不进去；要给某人写权限，得在 UI 里建角色 + 权限目标，或干脆给 `admin`。
3. **"晋级"要靠目录结构**：没有 promote API，所以流水线用 `build-artifacts/<应用>/<分支>/<版本>` 表达"在哪个环境待发布"，人在 UI 里看得懂，审计也清楚。
4. **没有 HA**：单副本 + 两个 PVC（filestore + Postgres）都必须备，重启期间不可用属正常。

### 17.4 什么时候值得升

| 诉求 | 最低版本 |
|---|---|
| 要漏洞扫描、仓库复制、promote/demote、自定义布局、SAML 单点、全包格式 | **Pro X** |
| 要 HA、联邦仓库、JAS 高级扫描、3 台服务器 | **Enterprise X** |
| 要边缘分发（Distribution Edge）、访问联邦 | **Enterprise+** |

升之前先算账：本环境 16C/31G 的单机，跑 Enterprise X 的 HA 至少还要两台 + 共享存储，实验环境不划算；真上生产再谈。

---

## 18. Packages 视图是什么？为什么里面是空的？怎么让东西进去

### 18.1 一句话

**Packages 不是目录，也不是上传入口，它是"按包格式解析出来的只读视图"。** 和 Artifacts 的目录树是**同一批数据**的两种看法：Artifacts 按"仓库 → 路径"看文件，Packages 按"包名 → 版本 → 文件"看包。

所以"往 Packages 里放东西"这个动作不存在——你只能往**仓库**里放，Packages 里有东西是放对了格式的副产品。

### 18.2 现在为什么是空的

因为 `build-artifacts` 的包类型是 **Generic（通用文件）**。Generic 没有"包"这个概念：`maven-demo.jar` 在它眼里就是一个文件，没有 GAV 坐标、没有 POM，自然也聚不成 `包 + 版本`。

实测对照：

| 仓库 | packageType | Packages 视图 |
|---|---|---|
| `build-artifacts` | Generic | **空**（文件都在 Artifacts 里，正常） |
| `example-repo-local` | Generic | 空 |
| 一个 Maven 仓库 | Maven | 会出现 `groupId : artifactId : version` 三级 |

### 18.3 什么格式才会长出"包"

要看仓库的 **Package Type**。OSS 免费版只支持 **Maven / Gradle / Ivy / SBT / Generic** 五种，所以本环境里**只有 Maven 类仓库能出包**（Gradle/Ivy/SBT 走的是同一套 Maven 布局，效果一样）。

Docker/npm/PyPI/Helm 这些在 OSS 里根本没有（见 §17.1），所以别指望在 Packages 里看到镜像或 npm 包。

Maven 包被识别的**硬条件**（少一个都不算包）：

```
maven-local/com/corp/demo/1.0.0/demo-1.0.0.pom     ← 必需，包的身份就靠它
maven-local/com/corp/demo/1.0.0/demo-1.0.0.jar
maven-local/com/corp/demo/maven-metadata.xml       ← 自动维护，不用手工传
```

只传 jar 不传 pom，结果就是"目录里有个 jar，Packages 里啥也没有"——这是最常见的困惑点。

### 18.4 怎么放（三种方式，按推荐顺序）

#### 方式 A：让 Maven 自己推（推荐，路径和 pom 都自动对）

`pom.xml` 里加发布地址：

```xml
<distributionManagement>
  <repository>
    <id>corp-maven</id>
    <url>http://192.168.200.12:30092/artifactory/maven-local</url>
  </repository>
</distributionManagement>
```

`~/.m2/settings.xml` 配凭据（id 要和上面一致）：

```xml
<servers>
  <server><id>corp-maven</id><username>admin</username><password>口令</password></server>
</servers>
```

然后：

```bash
mvn deploy -DskipTests
# 推完 Packages 里立刻出现 com.corp : demo : 1.0.0
```

Gradle 等价写法：

```groovy
publishing {
  repositories {
    maven {
      url = 'http://192.168.200.12:30092/artifactory/maven-local'
      credentials { username = 'admin'; password = '口令' }
      allowInsecureProtocol = true
    }
  }
}
```

#### 方式 B：curl 手工放（两条命令，缺一不可）

```bash
ARTI=http://192.168.200.12:30092/artifactory/maven-local
G=com/corp/demo; V=1.0.0

# 1) 先放 pom —— 没有它就不是包
curl -f -u admin:'<PASS>' -T ./pom.xml $ARTI/$G/$V/demo-$V.pom
# 2) 再放 jar
curl -f -u admin:'<PASS>' -T ./target/demo-$V.jar $ARTI/$G/$V/demo-$V.jar
```

`maven-metadata.xml` 由 Artifactory 自动生成（自己传反而会打架），所以不用管。

#### 方式 C：jfrog CLI

```bash
jf rt u ./pom.xml maven-local/com/corp/demo/1.0.0/demo-1.0.0.pom
jf rt u ./target/demo-1.0.0.jar maven-local/com/corp/demo/1.0.0/demo-1.0.0.jar
```

注意：CLI 只是省了拼 URL，**布局还得自己写对**，写错不会变成包。

### 18.5 建 Maven 仓库只能在 UI（API 被 Pro 锁）

实测 `PUT /api/repositories/maven-test` → `400 This REST API is available only in Artifactory Pro`，所以：

1. 登录 `http://192.168.200.12:30092/ui/`（admin）；
2. **Administration → Repositories → Create Repository**；
3. 选 **Maven**；
4. Repository Key 填 `maven-local`（字母数字和 `-`，别再改）；
5. **Create Repository**。

5 步搞定，之后 Packages 里就会随上传内容长出包。

### 18.6 放完怎么确认

```bash
# 1) 文件在不在（200 即已落库）
curl -s -o /dev/null -w '%{http_code}\n' -u admin:'<PASS>' \
  http://192.168.200.12:30092/artifactory/maven-local/com/corp/demo/1.0.0/demo-1.0.0.pom

# 2) 有没有被当成包（AQL 找 pom，有结果就是包）
curl -s -u admin:'<PASS>' -H 'Content-Type: text/plain' \
  --data 'items.find({"repo":"maven-local","name":{"$match":"*.pom"}}).limit(5)' \
  http://192.168.200.12:30092/artifactory/api/search/aql

# 3) UI 上看：Packages → 搜 demo → 看到版本 1.0.0
```

### 18.7 对当前项目的建议：**别把归档仓库改成 Maven**

现在 `build-artifacts`（Generic）承担的是"每次构建交付了什么"的归档职能：jar + sha256 + build-info.json，路径 `应用/分支/版本`。这套用 Generic 是对的——直观、能放任意文件、审计一眼看懂。

Maven 仓库解决的是**另一个问题**：让开发用 `<dependency>` 直接依赖你的包（依赖分发/私服）。如果哪天真要这个能力，**另建** `maven-local`，不要把 `build-artifacts` 改类型（改类型不会转换已有内容，只会让历史路径再也解析不出包）。
