---
title: Release 使用手册
service: release
type: usage
env: [dev, test, prod]
version: 1.0
status: active
owner: 高晨光
updated: 2026-12-13
paths: release/
---

# Release 使用手册

> 拿到一个包之后要做的全部事：**取 → 验 → 装 → 升 → 退**。

## 1. 开始之前

```bash
curl -sk -o /dev/null -w '%{http_code}\n' https://gitlab.corp.local/users/sign_in   # 200
tar --version | head -1                                                            # tar 1.3x
md5sum --version | head -1                                                         # coreutils
```

**判据**：GitLab 可达、`tar` 和 `md5sum` 存在（Windows 用 `certutil -hashfile`，或 WSL）。

**两个必须记住的约束**：

| 约束 | 说明 |
|---|---|
| 下载域名用 `gitlab.corp.local` | 不要用 `192.168.200.12`（内网 IP 换过，且证书不对） |
| 版本 = tag + sha8 | 形如 `1.0.10-c18fa270`；**没有** Jenkins 构建号 |

## 2. 第一次上手：从取包到跑起来（10 分钟）

### 第 1 步：找到要的版本

```bash
curl -sk -u root:$GITLAB_PAT \
  "https://gitlab.corp.local/api/v4/projects/4/packages?package_type=generic&per_page=20" \
  | jq -r '.[] | "\(.name)\t\(.version)"'
```

**输出示例**：

```
maven-demo	1.0.10-c18fa270
maven-demo	1.0.9-a3b91c04
```

**判据**：能看到目标版本。`name` 都是 `maven-demo`，靠 `version` 区分。

### 第 2 步：下载

```bash
V=1.0.10-c18fa270
curl -skL -u root:$GITLAB_PAT -o maven-demo-$V.tar.gz \
  "https://gitlab.corp.local/api/v4/projects/4/packages/generic/maven-demo/$V/maven-demo-$V.tar.gz"
ls -lh maven-demo-$V.tar.gz
```

**成功标志**：文件 20~25MB，不是 0 字节也不是几百字节（后者说明拿的是登录页或 404 页）。

### 第 3 步：解开并校验

```bash
mkdir -p /opt/release && cd /opt/release
tar xzf /path/to/maven-demo-$V.tar.gz
cd maven-demo-$V

ls -R | head -40
md5sum -c md5sum.txt
```

**看到什么**：

```
bin/myapp: OK
docs/README.md: OK
docs/install.md: OK
docs/upgrade.md: OK
docs/rollback.md: OK
manifest.txt: OK
```

**判据**：全部 `OK`，一个 `FAILED` 都不许有。有 FAILED 就**别继续**，重新下载。

### 第 4 步：看清单确认版本对

```bash
cat manifest.txt
```

**关键三行**：

```
tag=v1.0.10
commit=c18fa270
image=harbor.corp.local/apps/maven-demo@sha256:...
```

**判据**：`tag` 和 `commit` 与你要的版本一致；`image` 的 digest 与 Harbor 上该 tag 的 digest 一致。

```bash
# 核对 Harbor 上的 digest
curl -sk -u admin:$HARBOR_ADMIN_PASS \
  "https://harbor.corp.local/api/v2.0/projects/apps/repositories/maven-demo/artifacts/1.0.10-c18fa270" \
  | jq -r .digest
```

### 第 5 步：选一种方式部署

包里的 `docs/install.md` 覆盖四种方式，选一种：

| 方式 | 适用 | 一句话 |
|---|---|---|
| 二进制 | 单机 / 无容器 | `bin/myapp` 直接跑 jar |
| Docker | 有 docker 或 podman | `docker run` 拉 Harbor 镜像 |
| K8s | 已有集群 | `kubectl apply -k` 或 `helm install` |
| Helm | 要参数化/多环境 | `helm upgrade --install` |

**K8s 最快路径**：

```bash
kubectl -n prod-app get deploy maven-demo        # 看现状
helm upgrade --install maven-demo ./chart -n prod-app \
  --set image.tag=1.0.10-c18fa270
kubectl -n prod-app rollout status deploy/maven-demo --timeout=180s
```

**成功标志**：`deployment "maven-demo" successfully rolled out`；`curl` 业务接口返回 200。

## 3. 日常任务

### 任务 A：升级

```bash
cd /opt/release
tar xzf maven-demo-<新版本>.tar.gz && cd maven-demo-<新版本>
md5sum -c md5sum.txt

# 升级前记下当前状态（回退要用）
kubectl -n prod-app get deploy maven-demo -o yaml > /opt/release/backup-$(date +%F-%H%M).yaml

helm upgrade --install maven-demo ./chart -n prod-app \
  --set image.tag=<新版本>
kubectl -n prod-app rollout status deploy/maven-demo --timeout=180s
```

**判据**：rollout 成功 + 业务自检 200 + 观察 5 分钟无 5xx 上升。

**升级要不要停业务**：`RollingUpdate` 不停（副本滚动）；`Recreate` 会短暂中断。本项目是单副本 `Recreate` 的只有 Jenkins，业务服务是滚动。

### 任务 B：回退

**回退就是把旧包再装一遍**，不需要特殊命令：

```bash
helm upgrade --install maven-demo /opt/release/maven-demo-<旧版本>/chart -n prod-app \
  --set image.tag=<旧版本>
kubectl -n prod-app rollout status deploy/maven-demo --timeout=180s
```

或用 Helm 自带版本回退（更快）：

```bash
helm -n prod-app history maven-demo          # 看 revision 列表
helm -n prod-app rollback maven-demo 3       # 回到 revision 3
```

**判据**：`kubectl get pod` 的镜像 tag 变回旧版本；业务自检 200。

**注意数据**：如果新版本跑过数据库迁移，回退代码后**旧代码可能读不懂新表结构**。`docs/rollback.md` 里写了每个版本的迁移情况，回退前必查。

### 任务 C：只取某个文件不整包下载

```bash
# 列出包内文件（先看 API 返回的 file_name）
curl -sk -u root:$GITLAB_PAT \
  "https://gitlab.corp.local/api/v4/projects/4/packages?package_type=generic&per_page=1" \
  | jq -r '.[0]._links.web_path'

# 整包下完后按需解出单个文件
tar xzf maven-demo-$V.tar.gz maven-demo-$V/docs/install.md
```

### 任务 D：手动打一个包（不跑流水线）

```bash
V=1.0.10-c18fa270
D=maven-demo-$V
mkdir -p $D/{bin,docs}
cp target/maven-demo.jar $D/bin/
cp ../bin/myapp $D/bin/
cp README.md install.md upgrade.md rollback.md $D/docs/

# manifest
{
  echo "name=maven-demo"
  echo "tag=v1.0.10"
  echo "commit=c18fa270"
  echo "image=harbor.corp.local/apps/maven-demo@sha256:<digest>"
  echo "built=$(date -Iseconds)"
  find $D -type f | sort | while read f; do echo "$(stat -c%s \"$f\")  $f"; done
} > $D/manifest.txt

# md5（先算业务文件，最后把自己也加进去）
cd $D && find . -type f ! -name md5sum.txt | sort | xargs md5sum > md5sum.txt && cd ..

tar czf $D.tar.gz $D
```

**校验自产包**：`tar tzf $D.tar.gz | wc -l` 应 ≥ 6。

### 任务 E：上传到 GitLab

```bash
V=1.0.10-c18fa270
curl -sk --fail -u root:$GITLAB_PAT \
  --upload-file maven-demo-$V.tar.gz \
  "https://gitlab.corp.local/api/v4/projects/4/packages/generic/maven-demo/$V/maven-demo-$V.tar.gz" \
  -w '\nhttp=%{http_code}\n'
```

**成功标志**：`http=201`（首次）或 `200`（覆盖）。

**常见失败**：

| 码 | 原因 | 修法 |
|---|---|---|
| 401 | PAT 无效 | 换 `.env` 里的 `GITLAB_PAT` |
| 403 | scope 不含 `api` | 重建 PAT，勾 `api` |
| 404 | 项目 ID 错 | `GET /api/v4/projects?search=cicd` 查真实 ID |
| 413 | 包太大被 nginx 拒 | 调 GitLab 的 `client_max_body_size` |

### 任务 F：核对「包里的镜像」和「线上跑的镜像」是否一致

```bash
# 包里声明的
grep '^image=' manifest.txt

# 线上跑的
kubectl -n prod-app get deploy maven-demo \
  -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
```

**判据**：两者指向同一个 digest。不一致说明「包和线上不是同一版」——这是最容易出的合规问题。

## 4. 权限与角色

| 角色 | 权限 |
|---|---|
| Maintainer 及以上 | 上传包 |
| Reporter 及以上 | 下载包 |
| `GITLAB_PAT` 持有者 | 按 token 的 scope |

**包是只增不删的**：GitLab 没有「只能删自己」的约束，谁有 Maintainer 都能删任意包。所以 PAT 要按人发，不要共用。

## 5. 三条红线

1. **`md5sum -c` 不通过不许部署**。包里任何一个文件损坏，装上去可能起不来，而排查时你会以为是代码问题。
2. **不要在没记 `helm history` / 没存当前 yaml 的情况下升级**。回退要靠它，事后再想找「上一版是什么」只能翻日志。
3. **不要用 `192.168.200.12` 拼下载链接**。IP 会变、证书不匹配，别人拿到链接大概率下不了。一律 `https://gitlab.corp.local/`。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| 下载得到 0 字节 | `curl -I` 看状态码 | 401/404 被存成了文件 |
| `md5sum -c` FAILED | 重新下载 | 传输截断 |
| 包里没有 `bin/myapp` | `tar tzf \| grep bin` | 打包时 glob 没匹配 |
| 上传 422 | `GET /projects/4/releases` | Release 引用了不存在的 tag |
| 装完 Pod `ImagePullBackOff` | `kubectl describe pod` | Harbor 凭据 / digest 错 |
| 回退后接口报 500 | 看 `docs/rollback.md` 的迁移说明 | 数据库结构已前进 |

端到端实测数据见 [`08-design/制品交付与端到端验收.md`](../08-design/制品交付与端到端验收.md)。
