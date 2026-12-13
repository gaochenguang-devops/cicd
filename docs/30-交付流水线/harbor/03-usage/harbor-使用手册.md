---
title: Harbor 使用手册
service: harbor
type: usage
env: [dev, test, prod]
version: 2.15.4
status: active
owner: 高晨光
updated: 2026-12-13
paths: manifests/harbor/
---

# Harbor 使用手册

> 日常只有四件事：**推镜像、看扫描结果、清空间、给别人开权限**。全流程都给了「输什么 → 看到什么」。

## 1. 开始之前

```bash
kubectl -n harbor get pod | grep -v Running       # 应该为空
curl -sk -o /dev/null -w '%{http_code}\n' https://harbor.corp.local/api/v2.0/health   # 200
docker login harbor.corp.local -u admin           # 输 .env 的 HARBOR_ADMIN_PASS
```

**判据**：健康接口 200、`docker login` 显示 `Login Succeeded`。

**注意**：不要用 `192.168.200.12:30090`，那个 NodePort 已经关了。

## 2. 第一次上手：推一个镜像并看扫描结果（5 分钟）

### 第 1 步：给镜像打上 Harbor 的 tag

```bash
docker tag myapp:local harbor.corp.local/apps/myapp:1.0.0
```

**命名规则**：`<域名>/<项目>/<仓库>:<tag>`。项目不存在会推送失败（Harbor 不会自动建项目）。

### 第 2 步：推送

```bash
docker push harbor.corp.local/apps/myapp:1.0.0
```

**成功标志**：末尾出现 `1.0.0: digest: sha256:... size: ...`。

### 第 3 步：在 UI 里确认并等扫描

`https://harbor.corp.local` → `Projects` → `apps` → `myapp` → 点 `1.0.0`。

**看到什么**：`Vulnerabilities` 一列先显示 `Scanning`，约 30 秒~2 分钟变数字（如 `0 / 3 / 12 / 20`，对应 Critical/High/Medium/Low）。

**判据**：`Critical = 0`。不是 0 就要看详情决定升不升。

### 第 4 步：看漏洞详情

点数字 → 列出 CVE、受影响包、修复版本。

**怎么读**：`Severity=Critical` 且有 `Fixed in version` 的，必须升级；没有修复版本的，评估暴露面。

## 3. 日常任务

### 任务 A：建一个项目并给流水线授权

```bash
# 建项目（public=false 表示私有）
curl -sk -u admin:$HARBOR_ADMIN_PASS -X POST https://harbor.corp.local/api/v2.0/projects \
  -H 'Content-Type: application/json' \
  -d '{"project_name":"demo","public":false,"metadata":{"public":"false"}}'

# 建 robot 账号（只对 demo 有 push/pull 权限）
curl -sk -u admin:$HARBOR_ADMIN_PASS -X POST https://harbor.corp.local/api/v2.0/robots \
  -H 'Content-Type: application/json' \
  -d '{"name":"jenkins-demo","duration":-1,"level":"project","permissions":[{"kind":"project","namespace":"demo","access":[{"resource":"repository","action":"push"},{"resource":"repository","action":"pull"}]}]}'
```

**成功标志**：返回 JSON 里有 `"name":"robot$jenkins-demo"` 和 `"secret":"..."`。**secret 只显示一次**，立刻存进 `.env`。

### 任务 B：用 curl 查某个镜像的漏洞数（流水线就是这么做的）

```bash
curl -sk -u admin:$HARBOR_ADMIN_PASS \
  "https://harbor.corp.local/api/v2.0/projects/apps/repositories/maven-demo/artifacts/1.0.9?with_scan_overview=true" \
  | jq -r '.scan_overview["application/vnd.security.vulnerability.report; version=1.1"].summary.summary'
```

**输出示例**：

```json
{"total": 24, "fixable": 9, "summary": {"Critical": 0, "High": 9, "Medium": 6, "Low": 9}}
```

**判据**：`Critical = 0` 才允许上线。

**注意 URL 里的 `1.0.9`**：tag 里有 `/` 要编码成 `%2F`；用 digest 查询更可靠（`artifacts/sha256:...`）。

### 任务 C：清理旧镜像（腾空间）

**先配保留策略，别手删**：

UI → `Projects` → 项目 → `Policy` → `Tag Retention` → 添加规则：

| 规则 | 值 | 含义 |
|---|---|---|
| Repositories matching | `**` | 所有仓库 |
| Retain the most recently pushed | `10` | 每个仓库留最新 10 个 |
| Schedule | `Daily` / `0 0 2 * * *` | 每天凌晨 2 点跑 |

**成功标志**：`Policy` 页的 `Last Run` 显示时间，`History` 里有删除记录。

手工清一次（谨慎）：

```bash
# 列出某个仓库的所有 tag
curl -sk -u admin:$HARBOR_ADMIN_PASS \
  "https://harbor.corp.local/api/v2.0/projects/apps/repositories/maven-demo/artifacts?page_size=100" | jq -r '.[].tags[].name'

# 删指定 tag
curl -sk -u admin:$HARBOR_ADMIN_PASS -X DELETE \
  "https://harbor.corp.local/api/v2.0/projects/apps/repositories/maven-demo/artifacts/<tag>"
```

**注意**：删 tag 不会立刻释放磁盘——registry 的 blob 要等 GC。GC 在 UI 的 `Administration → Garbage Collection` 里手动触发或排期。

### 任务 D：让 K8s 能拉私有项目的镜像

```bash
kubectl -n dev-app create secret docker-registry harbor-regcred \
  --docker-server=harbor.corp.local \
  --docker-username='robot$jenkins' \
  --docker-password='<robot secret>' \
  --dry-run=client -o yaml | kubectl apply -f -
```

在 Deployment 里引用：

```yaml
spec:
  template:
    spec:
      imagePullSecrets:
      - name: harbor-regcred
```

**成功标志**：Pod 不再 `ImagePullBackOff`，`describe pod` 的事件里没有 `401 Unauthorized`。

### 任务 E：节点上 `docker pull` 报证书错

```bash
# ① 把 Harbor CA 放到节点信任目录
mkdir -p /etc/docker/certs.d/harbor.corp.local
openssl s_client -connect harbor.corp.local:443 -showcerts </dev/null 2>/dev/null \
  | openssl x509 -outform PEM > /etc/docker/certs.d/harbor.corp.local/ca.crt

# ② containerd 侧（K8s 用 containerd，不是 docker）
mkdir -p /etc/containerd/certs.d/harbor.corp.local
cp /etc/docker/certs.d/harbor.corp.local/ca.crt /etc/containerd/certs.d/harbor.corp.local/ca.crt
cat > /etc/containerd/certs.d/harbor.corp.local/hosts.toml <<'EOF'
server = "https://harbor.corp.local"
[host."https://harbor.corp.local"]
  capabilities = ["pull", "resolve"]
  skip_verify = true
EOF
systemctl restart containerd
```

**成功标志**：`crictl pull harbor.corp.local/apps/maven-demo:1.0.9` 成功。

**`skip_verify = true` 是妥协**：自签证书环境下最省事，但等于放弃了中间人防护。生产应装真 CA。

### 任务 F：Harbor 打不开 / 502

```bash
kubectl -n harbor get pod
kubectl -n harbor logs deploy/harbor-core --tail=50
kubectl -n harbor logs deploy/harbor-nginx --tail=30
```

按组件判断：

| 哪个挂了 | 症状 | 修法 |
|---|---|---|
| `harbor-core` | UI 502、API 500 | 看它连不连得上 `harbor-database` |
| `harbor-database-0` | core 起不来、`connection refused` | PG 挂了，查 PVC 和日志 |
| `harbor-nginx` | 完全打不开 | 重启它 |
| `harbor-trivy-0` | 扫描一直 Pending | 重启，检查 5Gi 卷是否满 |
| `harbor-registry` | push/pull 失败，UI 正常 | registry 卷满或进程挂 |

```bash
kubectl -n harbor rollout restart deploy/harbor-core deploy/harbor-nginx
kubectl -n harbor get pod -w
```

## 4. 权限与角色

| 角色 | 权限 |
|---|---|
| `admin` | 全部 |
| Project Admin | 管某个项目的成员、策略、镜像 |
| Developer | 推拉镜像 |
| Guest | 只读 |
| Robot Account | 按配置（通常只 push/pull） |

**流水线一律用 robot**，不要用 admin。admin 密码泄露比 robot 泄露严重得多。

## 5. 三条红线

1. **不要用 `latest` tag 推生产镜像**。Harbor 的保留策略按 tag 数清，`latest` 一旦被清，回退就找不到镜像了；且扫描结果无法对应具体版本。
2. **不要在没配 retention 的情况下长期推**。30Gi 的 registry 卷，按每天 10 个 300MB 镜像算，2 个月就满；满了之后 `push` 会失败，且 Harbor 可能整个不可用。
3. **不要手工删 `harbor-database` 的 PG 数据**。UI 里的项目、用户、策略全在 PG 里，删了要重建整个 Harbor。

## 6. 我卡住了去哪查

| 症状 | 命令 | 原因 |
|---|---|---|
| `docker push` 401 | `docker login` 重来 | token 过期 / robot 权限不足 |
| `docker push` 413 | 看 nginx 的 `client_max_body_size` | 镜像层太大被 nginx 拒 |
| 拉镜像 401 | `kubectl -n <ns> get secret harbor-regcred` | imagePullSecret 缺失或密码错 |
| 扫描不结束 | `kubectl -n harbor logs harbor-trivy-0` | trivy 资源不足 / 数据库更新失败 |
| 磁盘满 | `kubectl -n harbor exec harbor-registry-0 -- df -h /storage` | 未配 retention |
| 网页能开但 API 401 | 用 `-u admin:$HARBOR_ADMIN_PASS`，注意密码里有特殊字符要引号 | 认证头拼错 |

镜像流转的完整设计见 [`08-design/镜像与制品拉取.md`](../08-design/镜像与制品拉取.md)。
