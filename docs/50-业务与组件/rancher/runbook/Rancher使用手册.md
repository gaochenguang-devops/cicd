---
title: Rancher 用户使用手册
service: rancher
type: runbook
env: [all]                     # 待复核：适用环境
version: all                   # 待复核：对应组件版本
status: active
owner: 高晨光
updated: 2026-12-13
---

# Rancher 用户使用手册

> 面向：第一次用 Rancher 管集群的人。全程按"点哪里 → 填什么 → 看到什么 → 出错怎么办"写。
> 环境：Rancher **v2.13.3**，入口 **https://rancher.corp.local**，纳管单节点集群 `local`（K8s v1.32.13，8 核 / 31 GiB）
> 配套：《Rancher部署与汉化.md》讲怎么装出来，本手册讲装好之后怎么用。

---

## 0. 开箱前先确认三件事

### 0.1 能不能打开

浏览器输 `https://rancher.corp.local`。打不开按这个顺序查：

| 现象 | 原因 | 解决 |
|---|---|---|
| 域名解析失败 / 一直转圈后超时 | 本机 hosts 没配，域名被公网 DNS 污染到 `28.0.0.187` | hosts 加一行 `192.168.200.210 rancher.corp.local` |
| 提示"您的连接不是私密连接" | 内网 CA 没导入 | 双击项目根的 `corp-ca.crt` → 安装证书 → 受信任的根证书颁发机构 |
| 打开是 `421 unknown host` | 网关配置没生效（多半是改了 ConfigMap 没重建 Pod） | 见《Rancher部署与汉化.md》6.4 |

**Windows 加 hosts（需管理员）**

```powershell
notepad C:\Windows\System32\drivers\etc\hosts
# 末尾加一行：
# 192.168.200.210 rancher.corp.local
```

改完用 `ping rancher.corp.local` 验证，应该显示 `192.168.200.210`。

### 0.2 账号

| 用途 | 账号 | 密码 |
|---|---|---|
| 本地管理员 | `admin` | `${RANCHER_ADMIN_PASS}` |

这是 bootstrap 管理员，权限最大（相当于集群 owner + 全局管理员）。**日常别用它干活**，第 10 章讲怎么建普通账号。

忘了密码可以这样重置：

```bash
# 在服务器上执行，会生成一个新的随机密码并打印出来
kubectl -n cattle-system exec -it deploy/rancher -- reset-password
# 想指定新密码：-- reset-password -p '新密码'
```

### 0.3 界面语言

**第一次登录大概率是英文界面**，这不是装坏了。Rancher 2.13 的语言存在**浏览器 cookie `R_LOCALE`** 里（不是账号设置里，换浏览器/换电脑要重新设）。

改法：登录后点左下角语言（或右上角头像菜单 → Preferences → Language），选「简体中文」，页面会立刻变中文。

改完后 cookie 里应该有：

```
R_LOCALE=zh-hans
```

> 注意：中文包不是 100% 覆盖。像 `Show Configuration`、`Execute Shell`、`View Logs`、`Namespace`、`Image`、`Age` 这些仍然是英文，属于上游翻译缺失，不用管。

---

## 1. 登录与界面总览

### 1.1 登录

![登录页](../images/rancher-login.png)

1. 用户名填 `admin`
2. 密码填 `${RANCHER_ADMIN_PASS}`
3. 勾选「记住用户名」（可选，只记用户名不记密码）
4. 点蓝色按钮「使用本地用户登录」

进去后落在**首页**（全局视角），左边能看到 `local` 集群是 `Active`。

> 密码框右边的「显示」只是把密码明文显示出来，不涉及安全开关。

**登录失败怎么办**

| 提示 | 原因 |
|---|---|
| `Invalid username or password` | 密码错，或账号被禁用 |
| 页面提示 `Unauthorized` 且反复跳回登录页 | 浏览器时间不准（Rancher 校验 token 有效期），`chronyc makestep` 校准服务器与客户端时间 |
| 一直停在登录页转圈 | 打开 F12 看 `/v3-public/localProviders/local?action=login` 是否为 422，多半是代理或 DNS 问题 |

### 1.2 界面骨架

![首页](../images/rancher-home.png)

界面分三块，记住这个就能不迷路：

- **左侧窄条（图标）**：全局功能。Home（房子）、集群管理（船）、持续交付（三角）、虚拟化管理（立方体）、用户与认证（人）、扩展（拼图）、全局设置（地球）。
- **中间菜单栏**：左侧窄条选中哪一项，这里就展开对应菜单。悬停或点左上角 ☰ 可以展开/收起。
- **右侧主区域**：列表、详情、表单。

**最关键的一个概念：全局级 vs 集群级**

| | 全局（不选集群） | 集群级（选中某个集群） |
|---|---|---|
| 地址形态 | `/dashboard/home`、`/dashboard/c/_/manager/...` | `/dashboard/c/local/explorer/...` |
| 能管什么 | 集群清单、用户、全局设置、应用市场仓库 | 节点、工作负载、Service、存储、成员 |
| 菜单长什么样 | 集群管理 / 持续交付 / 用户 & 认证 / 扩展 / 全局设置 | 集群 / 项目·命名空间 / 节点 / 工作负载 / 应用 / 服务发现 / 存储 / 策略 |

顶部中间那个下拉是**集群切换器**（截图里显示 `local`）。从首页点集群名，或者用这个下拉，就能进入集群级视图。

**顶部条右边 7 个图标**，从左到右：

| 图标 | 作用 |
|---|---|
| 向上箭头 | 导入 YAML 文件（把一堆 yaml 直接 apply 进去） |
| 折线 | 查看/下载 kubectl 凭据（kubeconfig） |
| 剪贴板 | 复制 kubeconfig 到剪贴板 |
| 窗口 | 打开 **Kubectl Shell**（浏览器里的终端，最常用） |
| 放大镜 | 全局搜索（资源名、类型） |
| 书 | 帮助/文档 |
| 铃铛 | 通知（版本更新、告警） |

最右边紫色方块是**用户菜单**（偏好设置、登出）。

### 1.3 集群仪表板

点左侧「集群」，进 `local` 集群的仪表板。

![集群仪表板](../images/rancher-cluster.png)

这里一次能看到四类信息：

1. **头部**：提供商、K8s 版本、架构、创建时间。
2. **三个大数字**：资源总额（575）、节点数（1）、Deployment 数（65）。数字是集群实时总数，不是当前页的。
3. **容量三条**：
   - `Pod 已使用 85/110` —— 这里的 110 来自 kubelet 的 `maxPods`。**红了说明 Pod 数快满了**，不是内存不够。
   - `CPU 已预留 6.27/8 核（78.38%）` / `已使用 0.83/8 核（10.36%）` —— **预留**是 requests 之和，决定还能不能调度新 Pod；**已使用**是真实负载。做容量规划看预留，看压力看已使用。
   - `内存 已预留 13/31 GiB` / `已使用 21/31 GiB` —— 同上。
4. **Etcd / Scheduler / Controller Manager / Fleet 四个绿勾** —— 控制面健康。有一个变红就说明集群出问题了。

下面是**事件**表，默认按时间倒序。这是排查问题的第一站，第 4 章细讲。

---

## 2. 五分钟跑通一个应用（实战主线）

目标：从零建一个 nginx，能被访问，能看到日志，能扩缩容，能删干净。

### 2.1 先建一个命名空间

1. 左侧点「集群」→ 菜单里点「项目/命名空间」
2. 右上角点「创建命名空间」（在"不在项目内"那一行）
3. 名称填 `demo-hello`，其余留空
4. 点「创建」

> 命名空间和项目的关系：**项目是 Rancher 的概念，命名空间是 K8s 的**。一个项目可以包含多个命名空间，权限按项目授予。本集群现有 46 个命名空间，绝大多数没归到项目里（显示"不在项目内"），这是正常的。

### 2.2 创建 Deployment

1. 左侧「工作负载」→「Deployment」
2. 右上角点「创建」
3. 按下表填：

![创建 Deployment](../images/rancher-create-deploy.png)

| 字段 | 填什么 | 说明 |
|---|---|---|
| 命名空间 | `demo-hello` | 下拉选 |
| 名称 | `hello` | 小写字母数字和 `-`，全局唯一 |
| 描述 | 随便 | 可空 |
| 副本数量 | `2` | 就是 Pod 个数 |
| 容器名称 | `nginx` | 默认 `container-0`，建议改 |
| 容器镜像 | `192.168.200.12:30090/library/nginx:1.27-alpine` | **必须用内网 Harbor**，公网 docker.io 拉不动 |
| 镜像拉取策略 | `Always` | 默认。tag 不变时用 `IfNotPresent` 更快 |

4. 点右下角「创建」

**创建完去哪看**：页面自动跳到 Deployment 列表，几秒后 `hello` 会变成 `Active`。如果一直是 `0/2`，点进去看「状况」标签页。

> 小技巧：点右上角「以 YAML 文件编辑」，可以直接贴 yaml，比表单快。适合从别处拷贝过来的配置。

### 2.3 把它暴露成 Service

Pod 有了但外面访问不到，需要 Service。

1. 左侧「服务发现」→「Services」
2. 右上角点「创建」
3. 进去是一排**类型卡片**（不是下拉），选第一张 **`IP` / Cluster IP**（默认，集群内访问）。另外四张是 `EN`/External Name、`H`/Headless、`LB`/Load Balancer、`NP`/Node Port
4. 填：
   - 名称：`hello-svc`
   - 命名空间：`demo-hello`
   - 选择器：`app` = `hello`（**必须和 Deployment 的 Pod 标签一致**，否则后端为空）
   - 端口：名称 `http`，服务端口 `80`，目标端口 `80`
5. 右下角「创建」

**验证后端有没有挂上**：Service 列表里点进去，看「Pod」标签页有没有 2 个 Running 的 Pod。空的说明**选择器写错了**，这是最高频的错误。

### 2.4 验证访问

最省事的方式是直接在集群里 curl（不用配 Ingress）：

```bash
# 在服务器上执行。nginx:alpine 自带 busybox wget，不用另起容器
POD=$(kubectl -n demo-hello get pod -l app=hello -o jsonpath='{.items[0].metadata.name}')
kubectl -n demo-hello exec "$POD" -- wget -q -O- --spider http://hello-svc.demo-hello.svc.cluster.local/ && echo 200OK
```

想从浏览器访问，就得配 Ingress（第 7 章）。

### 2.5 看日志、进容器

进入「工作负载」→「Pod」，点任意一个 `hello-xxx` Pod 名：

![Pod 详情](../images/rancher-pod-detail.png)

页面上方是元信息（命名空间、Pod IP、所在节点、标签、注解），下面四个标签页：

- **容器 (1)**：容器列表
- **状况 (5)**：容器的状态细分（Ready、Initialized、ContainersReady 等）
- **最近事件 (4)**：这个 Pod 生命周期的全部事件，**排查必看**
- **相关资源 (0)**：关联的 Service / PVC 等

**看日志**：在「容器」标签页，把鼠标移到容器行最右边，出现 `⋮`，点它 → 选 **View Logs**。

![Pod 日志](../images/rancher-pod-logs.png)

日志面板从底部弹出，功能从左到右：

| 控件 | 用途 |
|---|---|
| 「容器: nginx」下拉 | 多容器 Pod 切容器 |
| 「回到底部」 | 日志实时滚动时，往上翻会停止跟随，点这个恢复 |
| 「清除」 | 清屏（只是清显示，不影响采集） |
| 「下载」 | 导出当前窗口内的日志文本 |
| 筛选输入框 | 关键字过滤（**筛选是前端过滤，不会去服务器重查**） |
| 右下「已连接」绿点 | 表示 WebSocket 长连接正常；变红说明连接断了，刷新页面 |

**进容器执行命令**：同一个 `⋮` → **Execute Shell**，会弹出浏览器终端，直接在里面敲 `ls`、`cat` 等。

> 两个菜单项是英文的（`View Logs` / `Execute Shell`），因为中文包没覆盖，正常。

**注意**：日志面板用的是长连接，如果 `gateway` 那层的 `proxy_read_timeout` 没调到 600s，看一两分钟就会自动断开，提示重连。本环境已经调好了。

### 2.6 扩缩容

Deployment 详情页右上角有个「比例」控件，`− 2 +`：

![Deployment 详情](../images/rancher-deploy-detail.png)

点 `+` 就直接加一个副本，点 `−` 减一个。**改完立即生效，没有二次确认**，生产环境手别抖。

等价命令：

```bash
kubectl -n demo-hello scale deploy hello --replicas=5
```

### 2.7 重启（滚动）

改不了配置想让它重来一遍：Deployment 详情页右上角 `⋮` → **重新部署**（Redeploy）。这会触发滚动更新，逐台替换，不会全停。

等价命令：

```bash
kubectl -n demo-hello rollout restart deploy hello
kubectl -n demo-hello rollout status deploy hello
```

### 2.8 回滚到上一个版本

Deployment 详情页 → 右上 `⋮` → **回滚**，会列出历史版本（每个 ReplicaSet 一个），选一个滚回去。

> 前提是 `revisionHistoryLimit` 没设成 0（默认 10）。如果之前把历史清空了就没得回。

### 2.9 删除

Deployment 详情页 → 右下「删除」→ 弹出确认框 → 点「删除」。

会连带删掉它管的 ReplicaSet 和 Pod，但**不会删 Service**，Service 得单独删。删命名空间会把里面所有东西一起删（危险，会二次确认）。

---

## 3. 日常工作：每天该看的四件事

### 3.1 首页：集群是不是 Active

打开就一眼。`Active` 是好的；`Unavailable` / `Updating` 挂了超过 10 分钟要查。

### 3.2 集群仪表板：容量有没有顶到红线

重点看两行：

- **Pod 已使用 x/110** —— 到 105 以上就该清理了
- **CPU/内存 已预留** —— 超过 85% 就再也调度不上新 Pod 了（会一直 `Pending`）

### 3.3 事件：有没有 Warning

集群仪表板下方的事件表，或左侧「事件」。**只看 Warning 和 Error**。

本环境当前有一条典型告警：

```
FailedToRetrieveImagePullSecret
pod/maven-demo-dev-67c47fd94-jntlm
Unable to retrieve some image pull secrets (harbor-regcred); attempting to pull the image may not succeed.
```

含义：Pod 上声明了 `imagePullSecret: harbor-regcred`，但这个 Secret 在该命名空间里不存在或名字对不上。**不一定马上失败**（镜像有缓存时照样能跑），但换新 tag 就会 `ImagePullBackOff`。

查法：

```bash
kubectl -n maven-gitops-dev get secret harbor-regcred
# 报 NotFound 就说明确实缺，从能用的命名空间复制一个：
kubectl -n dev-app get secret harbor-regcred -o yaml \
  | sed 's/namespace: dev-app/namespace: maven-gitops-dev/' \
  | kubectl apply -f -
```

### 3.4 节点

左侧「节点」：

![节点](../images/rancher-nodes.png)

看三列：**状态**（Ready）、**CPU/内存**（这里显示的是分配率，不是使用率）、**Pod**（该节点上的 Pod 数）。

单节点集群没有"调度"可言，节点 NotReady 就是全站故障，直接上服务器查。

---

## 4. 看懂工作负载：Deployment 详情页逐项说明

![Deployment 列表](../images/rancher-deployments.png)

列表页每行最右边的 `⋮` 是快捷操作（扩缩容、重新部署、回滚、删除、下载 YAML）。

点进去是详情页：

![Deployment 详情](../images/rancher-deploy-detail.png)

| 区域 | 含义 | 出问题时的信号 |
|---|---|---|
| 名字旁的状态标签 | `Active` = 副本数达标 | `Updating` 卡住 → 新 Pod 起不来 |
| Namespace / Labels | 命名空间、标签（镜像里显示的中文是 `标签`） | 选择器对不上 Service 就空 |
| Image | 镜像地址 | 私库拉不动会 `ImagePullBackOff` |
| Pod 重启 | 重启次数总和 | 非 0 就在「最近事件」里找 `Back-off restarting` |
| Ready | `2/2` = 期望 2 个，就绪 2 个 | `1/2` 说明有一个不健康 |
| Up-to-date / Available | 已更新到最新版本的副本 / 可用副本 | 两者不相等就是滚动更新卡住了 |
| Endpoints | 端口 | 空表示没有 Service 指向它 |
| 按状态划分的 Pod | 色块图，绿=Running，黄=Pending，红=Error | 有红块立刻点进去看事件 |

下面五个标签页：

- **Pod (2)**：当前副本，含 IP、节点、重启次数
- **服务 (1)**：哪些 Service 选中了它
- **Ingress**：哪些 Ingress 指向它
- **状况 (2)**：Deployment 自身的 conditions（`Progressing`、`Available`）
- **最近事件 (4)**：**排查第一站**
- **相关资源 (0)**：PVC、ConfigMap 等

### 4.1 YAML 在哪看、怎么改

详情页右上角「Show Configuration」→ 切到 YAML 标签，可以直接编辑保存。保存等价于 `kubectl apply`。

或者「下载 YAML」拿到本地改，改完用顶部条第一个图标（向上箭头）导入回来。

> **改了 YAML 里的 `spec.selector` 会报错**，选择器是不可变字段，必须删了重建。

### 4.2 常见的几种坏状态

| 状态 | 含义 | 先看什么 |
|---|---|---|
| `Pending` | 调度不上 | 事件里找 `Insufficient cpu/memory`、`node(s) had untolerated taint` |
| `ImagePullBackOff` | 镜像拉不下来 | 镜像地址拼错 / 私库没配 pull secret / 仓库不通 |
| `CrashLoopBackOff` | 容器起来就退出 | View Logs 看应用自己的报错，或 `Execute Shell` 里手动跑命令 |
| `Running` 但 Ready `0/1` | 存活探针没过 | 事件里找 `Readiness probe failed`，多半是探针路径/端口写错 |
| `Terminating` 卡住 | 删不掉 | 有 finalizer 或节点失联，`kubectl delete pod --force --grace-period=0` 兜底 |
| `Completed` | 正常结束（Job） | 不是错误 |

---

## 5. 配置与密钥

### 5.1 ConfigMap

左侧「存储」→「ConfigMaps」（在「更多资源」里也可能有）。点「创建」，两种填法：

- **表单**：一行一个 key=value
- **YAML**：适合一次贴多个 key

贴完点创建。挂进 Pod 有两种方式：

```yaml
# 方式一：整个当环境变量注入
envFrom:
  - configMapRef:
      name: my-config

# 方式二：挂成文件（推荐配置文件用这个）
volumes:
  - name: cfg
    configMap:
      name: my-config
containers:
  - volumeMounts:
      - name: cfg
        mountPath: /etc/myapp
```

> **坑**：ConfigMap 用 `subPath` 挂单个文件时，**改 ConfigMap 不会更新容器里的文件**（本环境的 nginx 网关就踩过这个，改了配置必须重启 Pod）。整个目录挂载才会热更新（延迟约 1 分钟）。

### 5.2 Secret

同一位置下面的「Secrets」。三种常用类型：

| 类型 | 用在哪 |
|---|---|
| `Opaque` | 随便存密钥、密码、token |
| `kubernetes.io/dockerconfigjson` | 私库拉取凭证（本环境的 `harbor-regcred` 就是这种） |
| `kubernetes.io/tls` | 证书 + 私钥 |

**创建 dockercfg 类型的简便方法**（不用手拼 base64）：

```bash
kubectl -n demo-hello create secret docker-registry harbor-regcred \
  --docker-server=192.168.200.12:30090 \
  --docker-username=admin \
  --docker-password='<换成 Harbor 的实际密码>'
```

然后在 Deployment 的「Pull Secrets」里选它，或 yaml 里写：

```yaml
spec:
  template:
    spec:
      imagePullSecrets:
        - name: harbor-regcred
```

> 界面上 Secret 的值默认打码（`••••`）。想看明文就点右边的眼睛图标，需要 `secrets` 的读权限。

### 5.3 环境变量

Deployment 创建表单 → 「环境变量」标签，一条条加。引用 Secret 时用「来自资源」模式，选 Secret 和 key，就不会把密码写进 yaml。

---

## 6. 服务发现：Service 与 Ingress

### 6.1 Service

![Service 列表](../images/rancher-services.png)

四种类型怎么选：

| 类型 | 谁能访问 | 本环境用在哪 |
|---|---|---|
| `ClusterIP` | 只有集群内 | 绝大多数服务（后端） |
| `NodePort` | 集群外，通过 `节点IP:30000-32767` | 应急/调试，比如 Rancher 自己的 32118 |
| `LoadBalancer` | 集群外，有独立 VIP | MetalLB 分配的 `192.168.200.200~215`，`gateway` 用的 210 |
| `ExternalName` | 把集群内名字映射到外部域名 | 少用 |

**排错口诀**：Service 访问不通，先看「Pod」标签页有没有后端。空的 90% 是选择器写错。

### 6.2 Ingress

左侧「服务发现」→「Ingresses」。本环境有 **ingress-nginx**（NodePort 30780/30443）和 **Istio**（VIP 192.168.200.200）两套，一般用 ingress-nginx。

创建时填：名称、命名空间、**规则**（域名 → 路径 → 后端 Service 和端口）。

**注意**：Ingress 的 host **不能填 IP**，K8s 会直接拒绝：

```
spec.rules[0].host: Invalid value: "192.168.200.12": must be a DNS name, not an IP address
```

### 6.3 三套入口别搞混（重要）

这个集群里同时有三条对外通道，新人最容易在这里绕晕：

| 入口 | VIP/端口 | 谁在用 | 特点 |
|---|---|---|---|
| **gateway（nginx 反代）** | `192.168.200.210:443` | 18 个 `*.corp.local` 站点，包括 Rancher 自己 | 单源 `gateway/nginx.conf` + reloader 热重载，加站点只改仓库文件后跑 440 脚本，Pod 不重启 |
| **ingress-nginx** | 节点 `30780/30443` | 给业务 Ingress 用 | 跟着 Ingress 资源自动变 |
| **Istio ingressgateway** | `192.168.200.200` | `maven-demo` 的灰度/路由实验 | 靠 Gateway + VirtualService 配置 |

判断方法：看域名在 `/etc/hosts` 里指向哪个 IP。指向 `210` 就是 gateway，指向 `200` 就是 Istio。

**新建业务域名走哪条**：优先 ingress-nginx（改 Ingress 就行，不用重启任何东西）。要挂到 `*.corp.local` 且需要统一证书的，才去改 gateway。

---

## 7. 存储

![存储](../images/rancher-storage.png)

本集群的存储由 **Longhorn** 提供，两个 StorageClass：

| 名称 | 回收策略 | 用途 |
|---|---|---|
| `longhorn`（默认） | Delete | 常规 PVC，删 PVC 连数据一起删 |
| `longhorn-static` | Retain | 需要保留数据的场景 |

**建 PVC 的步骤**：

1. 左侧「存储」→「PersistentVolumeClaims」→「创建」
2. 名称 `data`，命名空间选好
3. 存储类选 `longhorn`
4. 访问模式 `ReadWriteOnce`（单节点读写，最常用）
5. 容量填 `5Gi`
6. 创建

挂进 Pod：

```yaml
volumes:
  - name: data
    persistentVolumeClaim:
      claimName: data
```

**PVC 一直 Pending** 说明 Longhorn 没调度上，去看 Longhorn 的 Pod 和「存储」→「Volumes」页面。

---

## 8. 应用市场（Apps）

![已安装的应用](../images/rancher-apps.png)

「应用」→「已安装的应用」列出所有 Helm release。本环境 14 个，其中包括：

```
rancher 2.13.3            harbor 1.19.4
fleet 0.14.3              ingress-nginx 4.15.1
rancher-webhook 0.9.3     longhorn 1.12.2
cert-manager v1.21.3      rancher-turtles 0.25.4
maven-demo 1.0.0（dev-app / test-app / prod-app 各一份）
```

**注意**：这里的每一条都是一个 Helm release，`⋮` 里有「升级」「回滚」「删除」。**删这里等于 `helm uninstall`**，会真的把整套东西拆掉，操作前确认。

### 8.1 装一个新应用

1. 「应用」→「Chart」看能装什么

![Chart](../images/rancher-charts.png)

2. 左边是仓库列表（本环境 5 个：`rancher-charts`、`rancher-partner-charts`、`rancher-rke2-charts`、`harvester`、`partner-extensions`）
3. 找到一个 chart，点「安装」
4. 选命名空间、填 release 名称、按需改 values
5. 一路「下一步」→「安装」

> 纯内网环境装 chart 容易卡在拉镜像上。装之前先确认 chart 用的镜像能在 Harbor 里找到，否则 Pod 会 `ImagePullBackOff`。

### 8.2 加自己的 Chart 仓库

「Chart」→「Chart 仓库」→「创建」，填名称和 Git 仓库地址（sh.helm.repo 格式，或者 OCI 地址）。

---

## 9. 用户与权限

![用户](../images/rancher-users.png)

「用户 & 认证」下有四块：

- **用户**：本地账号列表
- **组**：外部认证（LDAP/OIDC）同步过来的组
- **角色**：内置 + 自定义
- **认证提供方**：本地 / LDAP / OIDC / SAML

### 9.1 建一个普通用户

1. 用户 → 「创建」
2. 用户名 `zhangsan`，填显示名、密码
3. 创建

建完这个账号**什么都看不到**，必须授权。

### 9.2 授权：集群成员 vs 项目成员

这是 Rancher 权限模型的核心，两层：

| 层 | 在哪配 | 常用角色 |
|---|---|---|
| 集群级 | 左侧「集群和项目成员」→「集群成员」→ 添加 | `Cluster Owner`（管整个集群）、`Cluster Member`（只读+能用） |
| 项目级 | 同一页 →「项目成员」→ 选项目 + 添加 | `Project Owner`、`Project Member`、`Read Only` |

**推荐做法**：给运维同学 `Cluster Member` + 具体项目的 `Project Owner`，不要直接给 `Cluster Owner`。

> **别想着用 kubectl 授权**。Rancher 的权限不是标准 RBAC 的 ClusterRole（`kubectl get clusterrole` 里只有 `cluster-owner` 一个，没有 `cluster-member`），而是 `clusterroletemplatebindings` / `projectroletemplatebindings` 这两个 CRD，手工要拼 `local://u-xxxxxxxx` 这种 principalId，很容易拼错还查不出。**授权一律走界面**。
>
> 只想知道"现在谁有什么权限"，可以查：

```bash
kubectl get clusterroletemplatebindings.management.cattle.io -A
kubectl get projectroletemplatebindings.management.cattle.io -A

# 看 admin 自己：先是全局 admin，再是 local 集群的 cluster-owner
kubectl get globalrolebindings.management.cattle.io \
  -o custom-columns='NAME:.metadata.name,ROLE:.globalRoleName,USER:.userName' --no-headers
```

### 9.3 接公司统一认证

本环境已经有 Keycloak（`keycloak.corp.local`），可以直接做成 OIDC 登录，省得每人建本地号。

路径：「用户 & 认证」→「认证提供方」→ 选 `OIDC` → 填 Issuer URL、Client ID、Client Secret（在 Keycloak 里建一个 client，回调地址填 `https://rancher.corp.local/verify-auth`）。

---

## 10. 多集群

### 10.1 导入一个已有集群

1. 首页右上「导入已有集群」
2. 填集群名称（建议和实际环境对应，如 `hz-prod`）
3. 点「创建」
4. 弹出的一段 `kubectl apply` 命令，**复制到目标集群的 master 上执行**

那段命令长这样（**别手抄，每次生成的 token 不同，一定从界面复制**）：

```bash
curl --insecure -sfL https://rancher.corp.local/v3/import/xxxxxxxxxxxxxxxxxxxxxxx.yaml | kubectl apply -f -
```

5. 回到 Rancher，集群状态从 `Pending` → `Waiting` → `Active`，一般 1~3 分钟

**一直 Pending 的排查顺序**：

```bash
# 在目标集群上
kubectl -n cattle-system get pods          # cattle-cluster-agent 起来了吗
kubectl -n cattle-system logs deploy/cattle-cluster-agent --tail=50
# 最常见报错：x509 certificate signed by unknown authority
# → 目标集群不信任 CORP Internal CA，需要先导入 corp-ca.crt
```

> `server-url` 是 `https://rancher.corp.local`，所以**目标集群必须能解析这个域名并访问 192.168.200.210**。跨网段的话要配 DNS 或 hosts。

### 10.2 创建新集群

「集群管理」→「创建」。Rancher 会用 RKE2 在目标机器上装 K8s。

**本环境不建议试**：单节点 8 核 31 GiB 已经跑了 80 个 Pod、CPU 预留 78%，再起一套集群资源不够，会直接 OOM。真要做就在别的机器上。

---

## 11. 工具与效率

### 11.1 Kubectl Shell（最常用）

顶部条第四个图标（小窗口），点开是浏览器里的终端，**已经在集群里、已经带好 kubeconfig**，不用在本地配任何东西。

常用几条：

```bash
kubectl get pods -A | grep -v Running     # 一眼看谁不正常
kubectl top pods -A --sort-by=memory | head -10
kubectl -n <ns> describe pod <pod>        # 事件 + 探针 + 挂载，全在这
kubectl get events -A --sort-by=.lastTimestamp | tail -30
```

> 这个终端是临时的，关掉就没了。要长期用就在自己机器上装 kubectl。

### 11.2 集群工具页

左侧「Tools」：

![集群工具](../images/rancher-tools.png)

里面是几个快捷卡片：Kubectl Shell、查看 API、下载 CLI 等。功能跟顶部条图标重复，当备用入口。

### 11.3 全局设置

![全局设置](../images/rancher-settings.png)

「全局设置」里最常改的几个：

| 设置项 | 作用 |
|---|---|
| `server-url` | Rancher 对自己的地址，改它要 patch Deployment 的 env（界面上是只读的） |
| `ui-dashboard-index` | Dashboard 静态包地址 |
| `auth-token-max-ttl-minutes` | 登录 token 有效期，默认 0（不过期） |
| `cluster-template-enforcement` | 是否强制用集群模板 |

> `server-url` 在界面上改不了，会报 `MethodNotAllow`。这是 Rancher 的保护机制，改法见部署文档 6.5。

---

## 12. 高频任务速查

| 我要做什么 | 点哪里 |
|---|---|
| 看某个服务为什么挂了 | 工作负载 → Pod → 点进去 →「最近事件」→ 容器行 `⋮` → View Logs |
| 改镜像版本 | Deployment 详情 → Show Configuration → YAML → 改 `image` → 保存 |
| 加副本 | Deployment 详情右上 `− N +` |
| 一键重来 | Deployment 详情 `⋮` → 重新部署 |
| 回到上个版本 | Deployment 详情 `⋮` → 回滚 |
| 进容器敲命令 | Pod → 容器行 `⋮` → Execute Shell |
| 导出日志给别人 | Pod → `⋮` → View Logs → 右下「下载」 |
| 看谁占内存最多 | Kubectl Shell：`kubectl top pods -A --sort-by=memory \| head` |
| 查一个资源的完整 yaml | 详情页 → Show Configuration → YAML → 右上「下载」 |
| 批量 apply 一堆 yaml | 顶部条第一个图标（向上箭头）→ 选文件 |
| 给新同事开账号 | 用户 & 认证 → 用户 → 创建 → 再去集群和项目成员授权 |
| 加一个新域名 | 见部署文档第六节（改 gateway ConfigMap + 重建 Pod） |

---

## 13. 故障对照表

| 现象 | 最可能的原因 | 处理 |
|---|---|---|
| 登录后界面还是英文 | 语言存浏览器 cookie，换机器就丢 | 界面里重新选「简体中文」，或设 `R_LOCALE=zh-hans` |
| Pod 一直 `Pending` | 资源不够 / 有污点 / PVC 没绑上 | 看「最近事件」，搜 `Insufficient`、`taint`、`unbound` |
| `ImagePullBackOff` | 镜像地址错 / 没有 pull secret / 仓库不通 | 先在服务器上 `crictl pull <镜像>` 试一下 |
| `CrashLoopBackOff` | 应用自己起不来 | View Logs；再看 `kubectl describe` 里的 `Exit Code`（137=被 OOM kill） |
| Service 访问 502 | 后端为空或端口不对 | Service →「Pod」标签页看有没有后端 |
| Ingress 404 | host 写错 / path 写错 / 后端名错 | Ingress 详情看 rules，注意 `pathType` |
| 页面转圈不刷新 | `/v3/subscribe` 长连接被掐 | 检查网关 `proxy_read_timeout`（本环境已设 600s） |
| 看日志一两分钟就断 | 同上 | 同上 |
| 浏览器证书警告 | 内网 CA 没导入 | 装 `corp-ca.crt` 到「受信任的根证书颁发机构」 |
| 打开是 `421 unknown host` | 域名没匹配到任何 server 块 | 服务器 `/etc/hosts` + 网关配置，见部署文档 6.4 |
| 集群一直 `Pending` | agent 连不上 server-url | 目标集群看 `cattle-cluster-agent` 日志 |
| 删除卡在 `Terminating` | finalizer / 节点失联 | `kubectl patch ... -p '{"metadata":{"finalizers":null}}'` 兜底 |
| 命名空间删不掉 | 里面还有资源或 finalizer | `kubectl api-resources --verbs=list --namespaced -o name \| xargs -n1 kubectl -n <ns> get --show-kind --ignore-not-found` 找残留 |

---

## 14. 附录：界面操作 ↔ 命令行对照

会命令行的话比点界面快十倍。对照表：

| 界面 | 命令 |
|---|---|
| 集群仪表板 | `kubectl cluster-info`、`kubectl top nodes` |
| 节点列表 | `kubectl get nodes -o wide` |
| 工作负载 → Deployment | `kubectl get deploy -A` |
| 工作负载 → Pod | `kubectl get pods -A -o wide` |
| 看日志 | `kubectl -n <ns> logs <pod> -f --tail=100` |
| 进容器 | `kubectl -n <ns> exec -it <pod> -- sh` |
| 扩缩容 | `kubectl -n <ns> scale deploy <name> --replicas=N` |
| 重启 | `kubectl -n <ns> rollout restart deploy <name>` |
| 回滚 | `kubectl -n <ns> rollout undo deploy <name>` |
| 看事件 | `kubectl get events -A --sort-by=.lastTimestamp` |
| 删资源 | `kubectl -n <ns> delete deploy <name>` |
| 已安装应用 | `helm list -A` |
| 应用市场仓库 | `helm repo list` |
| 集群成员 | `kubectl get clusterroletemplatebindings.management.cattle.io -A` |

Rancher 自己也有完整 API，跟界面 1:1 对应：

```bash
# 拿 token
curl -sk -X POST https://rancher.corp.local/v3-public/localProviders/local?action=login \
  -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"${RANCHER_ADMIN_PASS}","responseType":"json"}'

# 之后所有请求带 Authorization: Bearer <token>
curl -sk -H "Authorization: Bearer $TOKEN" https://rancher.corp.local/v3/clusters
```

> 用 PowerShell 的 `Invoke-RestMethod` 发这个登录会返回 422（Origin 校验），改用 `curl.exe` 或浏览器 fetch。

---

## 15. 几个容易踩的认知坑

1. **"Pod" 数字红了不等于资源不够**。`80/110` 是 kubelet 的 `maxPods` 上限，跟 CPU 内存无关。真正的资源瓶颈看「已预留」。
2. **"已预留"高但"已使用"低，仍然可能调度失败**。调度器只认 requests，不认实际用量。预留满了就再也塞不进新 Pod。
3. **改 ConfigMap 不一定生效**。`subPath` 挂载永不热更新，必须重启 Pod；整目录挂载约 1 分钟后生效。
4. **`cluster-agent` 和 `fleet-agent` 不是一回事**。前者负责 Rancher 和集群通信，后者管 GitOps 部署（Fleet）。集群 `Active` 但 GitOps 不动，去查 fleet-agent。
5. **删 Deployment 不会删 Service**，反过来也一样。命名空间才会全删。
6. **`View Logs` 面板里的「筛选」是前端过滤**，只过滤已加载的部分，日志很多时不等于搜索全文。要搜全文用 `kubectl logs | grep`。
7. **中文界面里夹着英文不是 bug**，是上游翻译没覆盖，功能完全正常。
