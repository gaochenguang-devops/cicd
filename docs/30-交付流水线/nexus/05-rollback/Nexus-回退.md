---
title: Nexus 回退
service: nexus
type: rollback
env: [all]
version: latest
status: active
owner: 高晨光
updated: 2026-12-13
paths:
  - manifests/nexus/
  - scripts/nexus/
---

# Nexus 回退

> 本环境 Nexus：`nexus` 命名空间，单副本 Deployment，镜像 `192.168.200.12:30090/library/nexus3:latest`，
> 数据在 PVC `nexus-data`（10Gi，StorageClass `local-nexus`）。
>
> **两个先天限制决定了本文的写法：**
> ① 镜像用 `latest`，没有版本号可回退，只能靠 **digest** 或镜像 tar 存档；
> ② Nexus 3 **官方不支持降级**（ODB schema 单向），所以「回退」实际只有一条路——**恢复数据快照**。

## 1. 回退决策

| 触发场景 | 回退动作 | 预计耗时 | 数据影响 |
|---|---|---|---|
| 换了 `latest` 指向的新镜像后起不来 | 3.1 A：按 digest 回到旧镜像 | 3 min | 无 |
| 新版本启动成功但仓库元数据异常 / 上传报错 | 3.2：恢复 `nexus-data` 快照 + 回到旧 digest | 15 min | 回退点之后的制品上传记录丢失 |
| 误删仓库 / 误改 blobstore 配置 | 3.2 + 3.3 | 20 min | 同上 |
| 升级后 ODB 已迁移、想退回旧版本 | **不可行**，见第 5 节 | — | — |

## 2. 回退前快照

**这是本文最关键的一节。** 因为不支持降级，备份是唯一的安全网。

```bash
TS=$(date +%Y%m%d-%H%M%S)

# 1) 先记录当前镜像 digest —— 没有它就无法回到"现在这个版本"
kubectl -n nexus get deploy nexus -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
crictl inspecti 192.168.200.12:30090/library/nexus3:latest 2>/dev/null | grep -m1 '"repoDigests"' -A2
# 或在能访问 Harbor 的机器上：
# curl -s -u "$HARBOR_ADMIN_USER:$HARBOR_ADMIN_PASS" \
#   "https://harbor.corp.local/api/v2.0/projects/library/repositories/nexus3/artifacts?page_size=5" \
#   | grep -o '"digest":"[^"]*"'

# 2) 停写后打包数据目录（PV 实际路径）
kubectl -n nexus scale deploy/nexus --replicas=0
kubectl -n nexus wait --for=delete pod -l app=nexus --timeout=120s

tar czf /root/backup/nexus-data-$TS.tgz -C /data nexus
tar tzf /root/backup/nexus-data-$TS.tgz | head -5
ls -lh /root/backup/nexus-data-$TS.tgz

# 3) 导出仓库定义（恢复后人工比对）
#    Nexus 起来后执行：
#    curl -u admin:*** http://localhost:8081/service/rest/v1/repositories > repos.json

kubectl -n nexus scale deploy/nexus --replicas=1
kubectl -n nexus rollout status deploy/nexus --timeout=300s
```

判据：tar 包能列出 `nexus/db/`、`nexus/blobs/` 两个目录，才算有效备份。

> 体积参考：本环境约 3–6 GB（含 maven-releases/snapshots 与 docker 代理缓存），压缩后 2–4 GB。

## 3. 回退步骤

### 3.1 应用层回退

**A. 按 digest 回到旧镜像（唯一可靠的镜像回退方式）**

```bash
OLD_DIGEST=sha256:xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx

kubectl -n nexus set image deploy/nexus \
  nexus=192.168.200.12:30090/library/nexus3@$OLD_DIGEST

kubectl -n nexus rollout status deploy/nexus --timeout=300s
```

**B. 本地镜像 tar 存档（Harbor 里 digest 也被覆盖时）**

```bash
# 事前：换镜像前先存一份
# crictl pull 192.168.200.12:30090/library/nexus3:latest
# crictl inspecti ... 记 digest
# 用 skopeo 存：
# skopeo copy docker://192.168.200.12:30090/library/nexus3@$OLD_DIGEST \
#   docker-archive:/root/backup/nexus3-$TS.tar

# 回退时从 tar 灌回容器运行时
# ctr -n k8s.io images import /root/backup/nexus3-$TS.tar
kubectl -n nexus set image deploy/nexus nexus=192.168.200.12:30090/library/nexus3@$OLD_DIGEST
```

**C. ReplicaSet 级回退（仅当 deployment 的 pod template 变过）**

```bash
kubectl -n nexus rollout undo deploy/nexus
```

注意：若只是 `latest` 背后镜像变了、yaml 没变，`rollout undo` **无效**——pod template 相同，K8s 认为没有变化。这种情况必须用 A。

### 3.2 数据层回退（真正的"回退"）

```bash
kubectl -n nexus scale deploy/nexus --replicas=0
kubectl -n nexus wait --for=delete pod -l app=nexus --timeout=120s

# 保留现场，别直接删
mv /data/nexus /data/nexus.broken-$(date +%s)

tar xzf /root/backup/nexus-data-<TS>.tgz -C /data
# nexus3 镜像内运行用户 uid=200
chown -R 200:200 /data/nexus

kubectl -n nexus scale deploy/nexus --replicas=1
kubectl -n nexus rollout status deploy/nexus --timeout=600s
```

判据：日志出现 `Started Sonatype Nexus`；`/data/nexus` 下 `db/`、`blobs/`、`etc/` 完整；无 `Orientation` 报错。

> 如果恢复后报 `Could not open local storage` 或 blobstore 校验失败，说明 tar 是在运行中打的、文件不一致。
> 只有停写后的备份才可恢复，这也是 2 节要求 `scale 0` 的原因。

### 3.3 配置回退

Nexus 的仓库配置存在数据目录里（`etc/` + ODB），不通过 K8s ConfigMap 管理。所以：

- 配置类"回退"= 恢复 `nexus-data` 快照（3.2）
- 单个仓库误改：用 REST API 改回来，不要动数据目录
  ```bash
  curl -u "$NEXUS_ADMIN_USER:$NEXUS_ADMIN_PASS" \
    -X PUT -H 'Content-Type: application/json' \
    --data @repo-fixed.json \
    http://nexus.corp.local/service/rest/v1/repositories/maven-releases
  ```
- Deployment 资源定义（副本/资源限制/探针）改错：`git revert` + `kubectl apply -f manifests/nexus/`

## 4. 一致性校验

| 检查项 | 命令 | 期望 |
|---|---|---|
| Pod 就绪 | `kubectl -n nexus get pod,pvc` | 1/1 Running，PVC Bound |
| 服务状态 | `curl -s http://nexus.corp.local/service/rest/v1/status` | `{"distributed":...}`，无 error |
| 健康检查 | `curl -s -o /dev/null -w '%{http_code}' http://nexus.corp.local/service/rest/v1/status/check` | `200` |
| 仓库列表 | `curl -u ... /service/rest/v1/repositories` | 与 `repos.json` 条数、名称一致 |
| 制品可读 | 从 `maven-public` 拉一个已知 pom | 200，内容正确 |
| 制品可写 | 向 `maven-snapshots` PUT 一个测试包 | 201 |
| 磁盘 | `df -h /data` | 使用率 < 80%（Nexus 写满会整体只读） |

## 5. 不可逆点（必读）

1. **Nexus 3 不支持版本降级。** 升级会迁移 ODB schema，旧版本二进制读不了新 schema。要"降级"只能连数据一起恢复到升级前，等价于丢失升级后写入的全部制品。
2. **`latest` 标签本身就是风险。** 只要有人重新 push `latest`，下次 Pod 重建就会悄悄换版本。规范做法：换镜像前记录 digest，并在 `manifests/nexus/` 里改用 `@sha256:` 固定。这条建议已记录但尚未落地，回退时请手工确认 digest。
3. **运行中打包的备份不可靠。** Nexus 的 ODB 与 blobstore 不是原子写入，必须停写后备份。
4. **恢复后 `admin` 密码以快照为准。** 如果恢复点之后改过密码，回退后要用旧密码登录。

## 6. 回退后必须做的事

- 在 `../02-install/Nexus制品仓库.md` 补「回退记录」：时间、回退点、丢失的制品范围
- 把本次使用的旧镜像 digest 写进文档，作为下一次的基线
- 推动把 `9999`/`latest` 改成固定 digest，消除「无法回退到具体版本」这个根因
- 通知下游：回退窗口内推送的制品需要重新发布
